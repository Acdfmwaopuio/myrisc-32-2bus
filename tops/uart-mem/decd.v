module uart_instr_decd
  (
   input [7:0] op,
   output reg  known
   );

   always @(*)
     case (op)
       8'h00,                  // PING
       8'h10,                  // LB
       8'h20:  known = 1'b1;   // SB
       default: known = 1'b0;
     endcase

endmodule
