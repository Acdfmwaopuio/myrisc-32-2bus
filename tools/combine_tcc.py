#!/usr/bin/env python3
"""Combine TCC .hex output with crt0, produce CPU-ready ram_init.hex (byte-per-line).
   
Usage: combine_tcc.py <tcc_hex> <crt0_hex> <output_hex>

The TCC hex is byte-per-line format (2 hex chars per line, @ address markers).
The crt0 hex is byte-per-line format with @00000000.
Output is byte-per-line @00000000... suitable for $readmemh into byte array.
"""
import sys
import os

def parse_hex(source_path):
    """Parse a byte-per-line hex file. Returns dict {address: byte_value}."""
    result = {}
    addr = 0
    with open(source_path) as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('//') or line.startswith('#'):
                continue
            if line.startswith('@'):
                # Parse address marker
                try:
                    addr = int(line[1:], 16)
                except ValueError:
                    pass
                continue
            # Single byte value
            try:
                val = int(line, 16)
                if 0 <= val <= 0xFF:
                    result[addr] = val
                    addr += 1
                else:
                    # Multi-byte value (old format compat)
                    for i in range(0, len(line), 2):
                        b = int(line[i:i+2], 16)
                        result[addr] = b
                        addr += 1
            except ValueError:
                continue
    return result


def find_main(hex_data):
    """Scan hex data for the 'main' function address.
    Returns the byte address of main, or 0 if not found."""
    # Check if main is at a known offset by looking for the entry point
    # Strategy: search for the first jal ra in the combined program that
    # calls back to a "main-like" function based on context
    # For now, the TCC places main last, so we find the last jal at a known pattern
    
    # Get all jal instructions and look for pattern
    words = {}
    max_addr = max(hex_data.keys()) if hex_data else 0
    
    for a in range(0, max_addr + 1, 4):
        b0 = hex_data.get(a, 0)
        b1 = hex_data.get(a + 1, 0)
        b2 = hex_data.get(a + 2, 0)
        b3 = hex_data.get(a + 3, 0)
        word = b3 << 24 | b2 << 16 | b1 << 8 | b0
        words[a] = word
    
    # Look for main as the start of the last function (TCC places main last)
    # Main function starts after all preceding code + padding
    # Heuristic: find the last jal that jumps forward
    
    jal_targets = set()
    for addr, word in sorted(words.items()):
        opcode = word & 0xFF
        if opcode == 0x2F:  # JAL
            imm = (word >> 16) & 0xFFFF
            if imm & 0x8000:  # negative offset
                continue  # backward jump (function call)
            target = addr + imm
            if target > addr:
                jal_targets.add(target)
    
    # Find the crt0 size (everything before the first jal instruction)
    crt0_end = 0
    for addr in sorted(words.keys()):
        opcode = words[addr] & 0xFF
        if opcode == 0x2F:  # First JAL is crt0's jump to main
            jal_imm = (words[addr] >> 16) & 0xFFFF
            if jal_imm & 0x8000:  # backward jump
                continue
            crt0_end = addr + 4
            break
    
    # The main function address is typically the target of the last forward JAL
    # from crt0. After prepending crt0, main's address = crt0_end + old_main_offset.
    return crt0_end


def main():
    if len(sys.argv) < 4:
        print(f"Usage: {sys.argv[0]} <tcc_hex> <crt0_hex> <output_hex>")
        sys.exit(1)
    
    tcc_hex = parse_hex(sys.argv[1])
    crt0_hex = parse_hex(sys.argv[2])
    output = sys.argv[3]
    
    if not tcc_hex:
        print("ERROR: Empty TCC hex data")
        sys.exit(1)
    
    # Determine TCC program boundaries
    tcc_addrs = sorted(tcc_hex.keys())
    tcc_min = tcc_addrs[0]
    tcc_max = tcc_addrs[-1]
    tcc_size = tcc_max - tcc_min + 1
    
    # Crt0 boundaries
    crt0_addrs = sorted(crt0_hex.keys())
    crt0_size = max(crt0_addrs) - min(crt0_addrs) + 1 if crt0_addrs else 0
    
    # Build merged image: crt0 first, then TCC program
    merged = {}
    
    # Place crt0 at 0
    for addr, val in crt0_hex.items():
        merged[addr] = val
    
    # Place TCC program after crt0
    offset = crt0_size
    for addr, val in tcc_hex.items():
        merged[addr + offset] = val
    
    # Patch crt0's JAL to main
    # Find the first JAL instruction in crt0 (it jumps to main)
    for addr in sorted(crt0_hex.keys()):
        if addr % 4 != 0:
            continue
        # Read 4 bytes as instruction
        b0 = crt0_hex.get(addr, 0)
        b1 = crt0_hex.get(addr + 1, 0)
        b2 = crt0_hex.get(addr + 2, 0)
        b3 = crt0_hex.get(addr + 3, 0)
        word = b3 << 24 | b2 << 16 | b1 << 8 | b0
        opcode = word & 0xFF
        if opcode == 0x2F:  # JAL
            # Compute new offset: main is at offset (after crt0), 
            # JAL is at addr, target = addr + offset
            # We need merged offset = (crt0_size + 0) - addr (main starts at TCC offset 0 + crt0_size)
            target = crt0_size  # main starts at the beginning of TCC program
            jal_off = target - addr
            if jal_off < -32768 or jal_off > 32767:
                print(f"WARNING: main offset {jal_off} out of range for JAL at @{addr:08X}")
                jal_off = 0
            # Encode new JAL: opcode | (rd << 8) | (rs1 << 12) | (offset << 16)
            new_word = (0x2F) | (1 << 8) | (0 << 12) | (jal_off & 0xFFFF) << 16
            # Write back (little-endian bytes)
            merged[addr] = new_word & 0xFF
            merged[addr + 1] = (new_word >> 8) & 0xFF
            merged[addr + 2] = (new_word >> 16) & 0xFF
            merged[addr + 3] = (new_word >> 24) & 0xFF
            print(f"Patched JAL main: offset={jal_off} (addr @{addr:04X} → @{target:04X})")
            break
    
    # Write output (byte-per-line)
    max_addr = max(merged.keys()) if merged else 0
    with open(output, 'w') as f:
        f.write("@00000000\n")
        for addr in range(max_addr + 1):
            f.write(f"{merged.get(addr, 0):02X}\n")
    
    tcc_words = (tcc_max - tcc_min + 1) // 4
    print(f"Merged: {crt0_size} bytes crt0 + {tcc_size} bytes TCC = {max_addr + 1} bytes total ({tcc_words} TCC words)")


if __name__ == '__main__':
    main()
