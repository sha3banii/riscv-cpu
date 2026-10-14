// Deliberately uses a global array the compiler can't see the contents
// of (extern, defined elsewhere) -- this needs the CPU to compute the
// array's address from the program counter (PC-relative addressing),
// which is what LUI/AUIPC are for. See whether this surfaces a real gap
// against decoder.sv's current support (branches/jumps/loads/stores;
// LUI/AUIPC not yet implemented).
extern int table[16];

int sum_table(void) {
  int sum = 0;
  for (int i = 0; i < 16; i++) {
    sum += table[i];
  }
  return sum;
}
