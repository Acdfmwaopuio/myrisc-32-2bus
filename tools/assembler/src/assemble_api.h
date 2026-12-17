#ifndef ASSEMBLE_API_H
#define ASSEMBLE_API_H

#include <stdint.h>
#include <stdbool.h>

bool asm_encode(const char *mnemonic, const char *operands, uint32_t *out);

#endif /* ASSEMBLE_API_H */
