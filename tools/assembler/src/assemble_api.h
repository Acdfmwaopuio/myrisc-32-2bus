#ifndef ASSEMBLE_API_H
#define ASSEMBLE_API_H

#include <stdint.h>
#include <stdbool.h>

/* Encode a single MyRISC-32 instruction.
 *
 * mnemonic: "addi", "lw", "iret", etc.  (NULL → false)
 * operands: operand string, e.g. "r1,r2,100" or "r1,0x1000". 
 *           NULL or "" for zero-operand instructions.
 * out: receives the 32-bit encoded instruction (little-endian TCC format).
 *
 * Returns true on success.  On error prints to stderr and returns false.
 */
bool asm_encode(const char *mnemonic, const char *operands, uint32_t *out);

#endif /* ASSEMBLE_API_H */
