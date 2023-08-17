`timescale 100ps/100ps
 
module rtl_model(
        input  ap_clk, ap_rst, 
        input  ap_ce, ap_start, ap_continue,
        input  [383:0] a, b,
        output ap_idle, ap_done, ap_ready,
        output [383:0] result,
        output result_valid
    );
    
    //Modulus prime defined as constant for now
    localparam [383:0] N = 384'h1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab;
    localparam [63:0] N_prime = 64'h89f3fffcfffcfffd;
    
    //FSM states
    localparam [2:0] 
        START = 3'b000,
        LOOP_1 = 3'b001,
        N_PRIME_STEP = 3'b010,
        LOOP_2 = 3'b011,
        FINAL_REDUCTION = 3'b100;
        
    reg [63:0] temp [11:0]; //reg memory that holds the full montogmery result
    reg [383:0] areg, breg;
    reg [2:0] current_state;
    reg [2:0] counter_i = 0; //reg used for main loop counting
    reg [4:0] counter_j = 0; //reg used for input loop counting
    reg [63:0] m; //reg that holds N_prime multiplication
    integer i=0;
    
    //comb logic for calculating temp mem address
    wire [8:0] i_shift_64; assign i_shift_64 = (counter_i << 6);
    
    reg [383:0] current_row;  //current row to be multiplied
    reg [63:0]  current_word; //current word to be multiplied
    reg [447:0] current_acc;  //current accumulator to be added
    wire [447:0] current_result; 
    
    mult384x64 mult384x32_inst(ap_clk,
                               ap_ce,
                               ap_rst,
                               current_row,
                               current_word,
                               current_acc,
                               current_result); //result + extra carry
    
    wire [127:0] P;
    mult64x64 mult64x64_inst(ap_clk,
                             ap_ce,
                             ap_rst,
                             current_result[63:0], //this will always be temp[counter[i]] which is the first calculated
                             N_prime,
                             P);
      
    always@(posedge ap_clk) begin
        if(ap_rst) begin
            current_state <= START;
            for(i=0; i<12; i=i+1)
                temp[i] <= 0;
            counter_i <= 0;
            counter_j <= 0;
            areg <= 0;
            breg <= 0;
        end
        else if(ap_ce)
            case(current_state) //start algorithm on active ap_start and reset everything
                START: if(ap_start) begin
                    current_state <= LOOP_1;
                    counter_i <= 0;
                    counter_j <= 0;
                    for(i=0; i<12; i=i+1)
                        temp[i] <= 0;
                    areg <= a;
                    breg <= b;
                end
            
                LOOP_1: begin //this is the first inner loop of the algorithm
                    if(counter_i == 3'd6)
                        current_state <= FINAL_REDUCTION;
                    else begin 
                        counter_j <= counter_j + 1'b1;
                        if(counter_j == 5'd0) begin
                            current_row  <= areg;
                            current_word <= breg >> i_shift_64;
                            current_acc <= {temp[counter_i + 6], 
                                temp[counter_i + 5], temp[counter_i + 4], temp[counter_i + 3],
                                temp[counter_i + 2], temp[counter_i + 1], temp[counter_i]};
                        end
                        else if(counter_j == 5'd29) begin //now we need 29 cycles for the output to be produced
                            current_state <= N_PRIME_STEP;
                            counter_j <= 0;
                            //save output
                            {temp[counter_i + 6], 
                             temp[counter_i + 5], temp[counter_i + 4], temp[counter_i + 3],
                             temp[counter_i + 2], temp[counter_i + 1], temp[counter_i]} <= current_result;
                        end
                    end
                end
            
                
                N_PRIME_STEP: begin //wait for m to be calculated as we can't move further without it
                  //we need 10 extra cycles for the mult64x64 module to produce m
                  counter_j <= counter_j + 1'b1;
                  if(counter_j == 5'd8) begin
                    m <= P[63:0];
                    current_state <= LOOP_2;
                    counter_j <= 0;
                  end
                end
            
                
                LOOP_2: begin //this is the second inner loop of the algorithm
                    counter_j <= counter_j + 1'b1;
                    if(counter_j == 5'd0) begin
                        current_row  <= N;
                        current_word <= m;
                        current_acc <= {temp[counter_i + 6], 
                                temp[counter_i + 5], temp[counter_i + 4], temp[counter_i + 3],
                                temp[counter_i + 2], temp[counter_i + 1], temp[counter_i]};
                    end
                    else if(counter_j == 5'd29) begin //we now we need 15 cycles for the output to be produced
                        current_state <= LOOP_1;
                        counter_j <= 0;
                        counter_i <= counter_i + 1'b1;
                        //save output
                        {temp[counter_i + 6], 
                         temp[counter_i + 5], temp[counter_i + 4], temp[counter_i + 3],
                         temp[counter_i + 2], temp[counter_i + 1], temp[counter_i]} <= current_result;
                    end
                end
              
                FINAL_REDUCTION: begin
                    if(ap_continue)
                        current_state <= START;
                end
            
        endcase
    end
    
    assign result = current_state == FINAL_REDUCTION ? {
                         temp[11], temp[10], temp[9], 
                         temp[8], temp[7], temp[6]} : 384'b0;
    
    assign ap_idle = ~ap_start;
    assign ap_ready = current_state == START;
    assign ap_done = current_state == FINAL_REDUCTION;
    assign result_valid = current_state == FINAL_REDUCTION;

endmodule

//DSP wrappers for 64 bit operations such as add, mult, mult-add and row multiplication

module delay_line#(
                   parameter WIDTH=17,
                   parameter LENGTH=1 
                   )(
                   input  wire clk, ce,
                   input  wire [WIDTH-1:0] DATA_IN,
                   output wire [WIDTH-1:0] DATA_OUT);

//this module delays a provided input of WIDTH bits by a number of LENGTH cycles
//in order to obtain high frequencies, a resgister is added as the last delay cycle
//this is used to sync the inputs and outputs of the 64bit multiplier modules   
   
generate
   
   if(LENGTH == 1) begin//only one delay cycle => we use a register direclty asit is faster
        
        genvar i;
        for(i=0; i<WIDTH;i=i+1) begin
            FDRE FDRE_inst (
                .Q(DATA_OUT[i]),   // 1-bit output: Data
                .C(clk),   // 1-bit input: Clock
                .CE(ce), // 1-bit input: Clock enable
                .D(DATA_IN[i]),   // 1-bit input: Data
                .R(1'b0)    // 1-bit input: Synchronous reset
            );
        end
        
   end
   else begin //else we use a SRL+REG for fast delay line
        
        wire A3, A2, A1, A0;
        assign {A3, A2, A1, A0} = LENGTH - 2; //we subtract one as last delay cycle will be done through register 
        wire [WIDTH-1:0] SLR_WIRE;            //the second subtract is because the idex starts from 0
       
        genvar i;
        for(i=0; i<WIDTH;i=i+1) begin
            FDRE FDRE_inst (
                .Q(DATA_OUT[i]),   // 1-bit output: Data
                .C(clk),   // 1-bit input: Clock
                .CE(ce), // 1-bit input: Clock enable
                .D(SLR_WIRE[i]),   // 1-bit input: Data
                .R(1'b0)    // 1-bit input: Synchronous reset
            );
        end
        
        for(i=0; i<WIDTH;i=i+1) begin
            SRL16E #(
                .INIT(16'h0000),        // Initial contents of shift register
                .IS_CLK_INVERTED(1'b0)  // Optional inversion for CLK
            )
            SRL16E_inst (
                .Q(SLR_WIRE[i]),  // 1-bit output: SRL Data
                .CE(ce),            // 1-bit input: Clock enable
                .CLK(clk),          // 1-bit input: Clock
                .D(DATA_IN[i]),     // 1-bit input: SRL Data
                // Depth Selection inputs: A0-A3 select SRL depth
                .A0(A0),
                .A1(A1),
                .A2(A2),
                .A3(A3) 
            );
        end
   end
endgenerate
    
endmodule

module mult64x64 (input clk,
                  input ce,
                  input sclr,
                  input [63:0] A,
                  input [63:0] B,
                  output [127:0] P);

wire [47:0] P1, PCOUT1;
wire [29:0] ACOUT1;

wire [47:0] PCOUT2;

wire [47:0] P3, PCOUT3;
wire [17:0] BCOUT3;
wire [16:0] A3, B3;
delay_line#(.WIDTH(17),.LENGTH(1)) delayA3(
                   clk, ce,
                   A[33:17],
                   A3);
delay_line#(.WIDTH(17),.LENGTH(1)) delayB3(
                   clk, ce,
                   B[16:0],
                   B3);
                   
                   
wire [47:0] PCOUT4;
wire [16:0] A4;
delay_line#(.WIDTH(17),.LENGTH(2)) delayA4(
                   clk, ce,
                   A[50:34],
                   A4);
                   
                   
wire [47:0] PCOUT5;
wire [16:0] A5, B5;
delay_line#(.WIDTH(17),.LENGTH(3)) delayA5(
                   clk, ce,
                   A[33:17],
                   A5);
delay_line#(.WIDTH(17),.LENGTH(3)) delayB5(
                   clk, ce,
                   B[33:17],
                   B5);
                   

wire [47:0] P6,PCOUT6;
wire [29:0] ACOUT6;
wire [16:0] A6, B6;
delay_line#(.WIDTH(17),.LENGTH(4)) delayA6(
                   clk, ce,
                   A[16:0],
                   A6);
delay_line#(.WIDTH(17),.LENGTH(4)) delayB6(
                   clk, ce,
                   B[50:34],
                   B6);


wire [47:0] PCOUT7;
wire [12:0] B7;
delay_line#(.WIDTH(13),.LENGTH(5)) delayB7(
                   clk, ce,
                   B[63:51],
                   B7);
                   
                   
wire [47:0] PCOUT8;
wire [16:0] A8, B8;
delay_line#(.WIDTH(17),.LENGTH(6)) delayA8(
                   clk, ce,
                   A[33:17],
                   A8);
delay_line#(.WIDTH(17),.LENGTH(6)) delayB8(
                   clk, ce,
                   B[50:34],
                   B8);
                   
                   
wire [47:0] PCOUT9;
wire [16:0] A9, B9;
delay_line#(.WIDTH(17),.LENGTH(7)) delayA9(
                   clk, ce,
                   A[50:34],
                   A9);
delay_line#(.WIDTH(17),.LENGTH(7)) delayB9(
                   clk, ce,
                   B[33:17],
                   B9);
                   
 
wire [47:0] PCOUT10, P10;
wire [29:0] ACOUT10;
wire [12:0] A10;
wire [16:0] B10;
delay_line#(.WIDTH(13),.LENGTH(8)) delayA10(
                   clk, ce,
                   A[63:51],
                   A10);
delay_line#(.WIDTH(17),.LENGTH(8)) delayB10(
                   clk, ce,
                   B[16:0],
                   B10);
                   
                   
wire [47:0] PCOUT11;
wire [16:0] B11;
delay_line#(.WIDTH(17),.LENGTH(9)) delayB11(
                   clk, ce,
                   B[33:17],
                   B11);
                   
                   
wire [47:0] PCOUT12;
wire [16:0] A12, B12;
delay_line#(.WIDTH(17),.LENGTH(10)) delayA12(
                   clk, ce,
                   A[50:34],
                   A12);
delay_line#(.WIDTH(17),.LENGTH(10)) delayB12(
                   clk, ce,
                   B[50:34],
                   B12);

                   
wire [47:0] PCOUT13, P13;
wire [17:0] BCOUT13;
wire [16:0] A13;
wire [12:0] B13;
delay_line#(.WIDTH(17),.LENGTH(11)) delayA13(
                   clk, ce,
                   A[33:17],
                   A13);
delay_line#(.WIDTH(13),.LENGTH(11)) delayB13(
                   clk, ce,
                   B[63:51],
                   B13);
                   

wire [47:0] PCOUT14;
wire [16:0] A14;
delay_line#(.WIDTH(17),.LENGTH(12)) delayA14(
                   clk, ce,
                   A[50:34],
                   A14);
                   
                   
wire [47:0] PCOUT15, P15;
wire [29:0] ACOUT15;
wire [12:0] A15;
wire [16:0] B15;
delay_line#(.WIDTH(13),.LENGTH(13)) delayA15(
                   clk, ce,
                   A[63:51],
                   A15);
delay_line#(.WIDTH(17),.LENGTH(13)) delayB15(
                   clk, ce,
                   B[50:34],
                   B15); 
                   
                   
wire [47:0] P16;
wire [12:0] B16;
delay_line#(.WIDTH(13),.LENGTH(14)) delayB16(
                   clk, ce,
                   B[63:51],
                   B16);                                     
///////////////////////////////////////////////////FIRST DSP///////////////////////////////////////////////////////////////////////////////  
DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),     
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst1 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT1),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT1),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P1),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(48'b0),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000110101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0, A[16:0]}),                           // 30-bit input: A data
      .B({1'b0, B[16:0]}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   ///////////////////////////////////////////////////SECOND DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst2 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT2),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT1),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT1),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({1'b0, B[33:17]}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////THIRD DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(2),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst3 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(BCOUT3),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT3),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P3),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT2),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A3}),                           // 30-bit input: A data
      .B({1'b0, B3}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////FOURTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("CASCADE"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst4 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT4),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(BCOUT3),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT3),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A4}),                           // 30-bit input: A data
      .B(18'b0),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   
   ///////////////////////////////////////////////////FIFTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst5 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT5),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT4),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A5}),                           // 30-bit input: A data
      .B({1'b0,B5}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   
   ///////////////////////////////////////////////////SIXTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(2),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst6 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT6),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT6),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P6),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT5),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A6}),                           // 30-bit input: A data
      .B({1'b0,B6}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
    
   ///////////////////////////////////////////////////SEVENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst7 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT7),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT6),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT6),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({5'b0,B7}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
  
  
  
   ///////////////////////////////////////////////////EIGTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst8 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT8),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT7),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A8}),                           // 30-bit input: A data
      .B({1'b0,B8}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   
   ///////////////////////////////////////////////////NINTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst9 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT9),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT8),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A9}),                           // 30-bit input: A data
      .B({1'b0,B9}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////TENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(2),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst10 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT10),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT10),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P10),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT9),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({17'b0,A10}),                           // 30-bit input: A data
      .B({1'b0,B10}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////ELEVENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst11 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT11),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT10),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT10),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({1'b0,B11}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)      
);


 ///////////////////////////////////////////////////TWELFTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst12 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT12),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT11),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A12}),                           // 30-bit input: A data
      .B({1'b0,B12}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////THIRTEENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(2),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst13 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(BCOUT13),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT13),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P13),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT12),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A13}),                           // 30-bit input: A data
      .B({5'b0,B13}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );


     ///////////////////////////////////////////////////FOURTEENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("CASCADE"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst14 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT14),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(BCOUT13),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT13),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A14}),                           // 30-bit input: A data
      .B(18'b0),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)      
);


 ///////////////////////////////////////////////////FIFTEENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(2),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst15 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT15),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT15),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P15),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT14),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({17'b0,A15}),                           // 30-bit input: A data
      .B({1'b0,B15}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );


 ///////////////////////////////////////////////////FINAL DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst16 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P16),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT15),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT15),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({5'b0,B16}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );


    //create delays for final output
    wire [16:0] P15_delay;
    delay_line#(.WIDTH(17),.LENGTH(1)) delayP15(
                   clk, ce,
                   P15[16:0],
                   P15_delay); 
    
    wire [16:0] P13_delay;
    delay_line#(.WIDTH(17),.LENGTH(3)) delayP13(
                   clk, ce,
                   P13[16:0],
                   P13_delay); 
    
    wire [16:0] P10_delay;
    delay_line#(.WIDTH(17),.LENGTH(6)) delayP10(
                   clk, ce,
                   P10[16:0],
                   P10_delay); 
                   
                   
    wire [16:0] P6_delay;
    delay_line#(.WIDTH(17),.LENGTH(10)) delayP6(
                   clk, ce,
                   P6[16:0],
                   P6_delay); 
                   
    wire [16:0] P3_delay;
    delay_line#(.WIDTH(17),.LENGTH(13)) delayP3(
                   clk, ce,
                   P3[16:0],
                   P3_delay);  
                   
    wire [16:0] P1_delay;
    delay_line#(.WIDTH(17),.LENGTH(15)) delayP1(
                   clk, ce,
                   P1[16:0],
                   P1_delay);                               
    
    assign P = {P16[25:0], P15_delay, P13_delay, P10_delay, P6_delay, P3_delay, P1_delay};

endmodule


module madd64 (input clk,
               input ce,
               input sclr,
               input [63:0] A,
               input [63:0] B,
               input [63:0] C,
               output [127:0] P);
  
wire [47:0] P1, PCOUT1;
wire [29:0] ACOUT1;
wire [16:0] C1;
delay_line#(.WIDTH(17),.LENGTH(1)) delayC1(
                   clk, ce,
                   C[16:0],
                   C1);

wire [47:0] PCOUT2, PCOUT2_add;
wire [46:0] C2;
delay_line#(.WIDTH(47),.LENGTH(3)) delayC2(
                   clk, ce,
                   C[63:17],
                   C2);

wire [47:0] P3, PCOUT3;
wire [17:0] BCOUT3;
wire [16:0] A3, B3;
delay_line#(.WIDTH(17),.LENGTH(2)) delayA3(
                   clk, ce,
                   A[33:17],
                   A3);
delay_line#(.WIDTH(17),.LENGTH(2)) delayB3(
                   clk, ce,
                   B[16:0],
                   B3);
                   
                   
wire [47:0] PCOUT4;
wire [16:0] A4;
delay_line#(.WIDTH(17),.LENGTH(3)) delayA4(
                   clk, ce,
                   A[50:34],
                   A4);
                   
                   
wire [47:0] PCOUT5;
wire [16:0] A5, B5;
delay_line#(.WIDTH(17),.LENGTH(4)) delayA5(
                   clk, ce,
                   A[33:17],
                   A5);
delay_line#(.WIDTH(17),.LENGTH(4)) delayB5(
                   clk, ce,
                   B[33:17],
                   B5);
                   

wire [47:0] P6,PCOUT6;
wire [29:0] ACOUT6;
wire [16:0] A6, B6;
delay_line#(.WIDTH(17),.LENGTH(5)) delayA6(
                   clk, ce,
                   A[16:0],
                   A6);
delay_line#(.WIDTH(17),.LENGTH(5)) delayB6(
                   clk, ce,
                   B[50:34],
                   B6);


wire [47:0] PCOUT7;
wire [12:0] B7;
delay_line#(.WIDTH(13),.LENGTH(6)) delayB7(
                   clk, ce,
                   B[63:51],
                   B7);
                   
                   
wire [47:0] PCOUT8;
wire [16:0] A8, B8;
delay_line#(.WIDTH(17),.LENGTH(7)) delayA8(
                   clk, ce,
                   A[33:17],
                   A8);
delay_line#(.WIDTH(17),.LENGTH(7)) delayB8(
                   clk, ce,
                   B[50:34],
                   B8);
                   
                   
wire [47:0] PCOUT9;
wire [16:0] A9, B9;
delay_line#(.WIDTH(17),.LENGTH(8)) delayA9(
                   clk, ce,
                   A[50:34],
                   A9);
delay_line#(.WIDTH(17),.LENGTH(8)) delayB9(
                   clk, ce,
                   B[33:17],
                   B9);
                   
 
wire [47:0] PCOUT10, P10;
wire [29:0] ACOUT10;
wire [12:0] A10;
wire [16:0] B10;
delay_line#(.WIDTH(13),.LENGTH(9)) delayA10(
                   clk, ce,
                   A[63:51],
                   A10);
delay_line#(.WIDTH(17),.LENGTH(9)) delayB10(
                   clk, ce,
                   B[16:0],
                   B10);
                   
                   
wire [47:0] PCOUT11;
wire [16:0] B11;
delay_line#(.WIDTH(17),.LENGTH(10)) delayB11(
                   clk, ce,
                   B[33:17],
                   B11);
                   
                   
wire [47:0] PCOUT12;
wire [16:0] A12, B12;
delay_line#(.WIDTH(17),.LENGTH(11)) delayA12(
                   clk, ce,
                   A[50:34],
                   A12);
delay_line#(.WIDTH(17),.LENGTH(11)) delayB12(
                   clk, ce,
                   B[50:34],
                   B12);

                   
wire [47:0] PCOUT13, P13;
wire [17:0] BCOUT13;
wire [16:0] A13;
wire [12:0] B13;
delay_line#(.WIDTH(17),.LENGTH(12)) delayA13(
                   clk, ce,
                   A[33:17],
                   A13);
delay_line#(.WIDTH(13),.LENGTH(12)) delayB13(
                   clk, ce,
                   B[63:51],
                   B13);
                   

wire [47:0] PCOUT14;
wire [16:0] A14;
delay_line#(.WIDTH(17),.LENGTH(13)) delayA14(
                   clk, ce,
                   A[50:34],
                   A14);
                   
                   
wire [47:0] PCOUT15, P15;
wire [29:0] ACOUT15;
wire [12:0] A15;
wire [16:0] B15;
delay_line#(.WIDTH(13),.LENGTH(14)) delayA15(
                   clk, ce,
                   A[63:51],
                   A15);
delay_line#(.WIDTH(17),.LENGTH(14)) delayB15(
                   clk, ce,
                   B[50:34],
                   B15); 
                   
                   
wire [47:0] P16;
wire [12:0] B16;
delay_line#(.WIDTH(13),.LENGTH(15)) delayB16(
                   clk, ce,
                   B[63:51],
                   B16);                                     
///////////////////////////////////////////////////FIRST DSP///////////////////////////////////////////////////////////////////////////////  
DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),     
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(1),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst1 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT1),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT1),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P1),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(48'b0),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000110101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0, A[16:0]}),                           // 30-bit input: A data
      .B({1'b0, B[16:0]}),                           // 18-bit input: B data
      .C({31'b0, C1}),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(ce),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(sclr),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   ///////////////////////////////////////////////////SECOND DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(1),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst2 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT2),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT1),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT1),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({1'b0, B[33:17]}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(ce),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(sclr),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   ///////////////////////////////////////////////////EXTRA DSP FOR A*B+C///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),
      .USE_MULT("NONE"), //we don't need the multiplier here                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(0),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(0),                          // Pipeline stages for A (0-2)
      .BCASCREG(0),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(0),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(1),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(0),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst2_add(
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT2_add),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT2),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),                // 4-bit input: ALU control
      .CARRYINSEL(3'b000),             // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                   // 5-bit input: INMODE control
      .OPMODE(9'b000011100),//PCIN+C   // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B(18'b0),                           // 18-bit input: B data
      .C({1'b0, C2}),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(1'b0),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(1'b0),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(ce),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(1'b0),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(sclr),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(1'b0),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////THIRD DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(2),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst3 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(BCOUT3),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT3),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P3),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT2_add),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A3}),                           // 30-bit input: A data
      .B({1'b0, B3}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////FOURTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("CASCADE"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst4 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT4),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(BCOUT3),                     // 18-bit input: B cascade
      .CARRYCASCIN(),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT3),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A4}),                           // 30-bit input: A data
      .B(18'b0),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   
   ///////////////////////////////////////////////////FIFTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst5 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT5),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT4),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A5}),                           // 30-bit input: A data
      .B({1'b0,B5}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   
   ///////////////////////////////////////////////////SIXTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(2),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst6 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT6),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT6),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P6),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT5),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A6}),                           // 30-bit input: A data
      .B({1'b0,B6}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
    
   ///////////////////////////////////////////////////SEVENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst7 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT7),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT6),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT6),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({5'b0,B7}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
  
  
  
   ///////////////////////////////////////////////////EIGTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst8 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT8),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT7),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A8}),                           // 30-bit input: A data
      .B({1'b0,B8}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   
   ///////////////////////////////////////////////////NINTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst9 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT9),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT8),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A9}),                           // 30-bit input: A data
      .B({1'b0,B9}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////TENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(2),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst10 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT10),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT10),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P10),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT9),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({17'b0,A10}),                           // 30-bit input: A data
      .B({1'b0,B10}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////ELEVENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst11 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT11),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT10),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT10),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({1'b0,B11}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)      
);


 ///////////////////////////////////////////////////TWELFTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst12 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT12),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT11),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A12}),                           // 30-bit input: A data
      .B({1'b0,B12}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   
   ///////////////////////////////////////////////////THIRTEENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(2),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst13 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(BCOUT13),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT13),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P13),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT12),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A13}),                           // 30-bit input: A data
      .B({5'b0,B13}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );


     ///////////////////////////////////////////////////FOURTEENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("CASCADE"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst14 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT14),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(BCOUT13),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT13),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({13'b0,A14}),                           // 30-bit input: A data
      .B(18'b0),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)      
);


 ///////////////////////////////////////////////////FIFTEENTH DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("DIRECT"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(2),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(2),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst15 (
      // Cascade outputs: Cascade Ports
      .ACOUT(ACOUT15),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(PCOUT15),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P15),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT14),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A({17'b0,A15}),                           // 30-bit input: A data
      .B({1'b0,B15}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(ce),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );


 ///////////////////////////////////////////////////FINAL DSP///////////////////////////////////////////////////////////////////////////////
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .A_INPUT("CASCADE"),
      .B_INPUT("DIRECT"),                
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(2),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(0),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(1),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst16 (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P16),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(ACOUT15),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(PCOUT15),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE(4'b000),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b001010101),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(30'b0),                           // 30-bit input: A data
      .B({5'b0,B16}),                           // 18-bit input: B data
      .C(48'b0),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(ce),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(1'b0),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(ce),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(1'b0),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(sclr),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );


    //create delays for final output
    wire [16:0] P15_delay;
    delay_line#(.WIDTH(17),.LENGTH(1)) delayP15(
                   clk, ce,
                   P15[16:0],
                   P15_delay); 
    
    wire [16:0] P13_delay;
    delay_line#(.WIDTH(17),.LENGTH(3)) delayP13(
                   clk, ce,
                   P13[16:0],
                   P13_delay); 
    
    wire [16:0] P10_delay;
    delay_line#(.WIDTH(17),.LENGTH(6)) delayP10(
                   clk, ce,
                   P10[16:0],
                   P10_delay); 
                   
                   
    wire [16:0] P6_delay;
    delay_line#(.WIDTH(17),.LENGTH(10)) delayP6(
                   clk, ce,
                   P6[16:0],
                   P6_delay); 
                   
    wire [16:0] P3_delay;
    delay_line#(.WIDTH(17),.LENGTH(13)) delayP3(
                   clk, ce,
                   P3[16:0],
                   P3_delay);  
                   
    wire [16:0] P1_delay;
    delay_line#(.WIDTH(17),.LENGTH(16)) delayP1(
                   clk, ce,
                   P1[16:0],
                   P1_delay);                               
    
    assign P = {P16[25:0], P15_delay, P13_delay, P10_delay, P6_delay, P3_delay, P1_delay};
    
endmodule     


//this module produces a row computation in the Montgomery Multiplication algorithm in module mont_mult384
//it uses parallel DSPs to calculate all partial products followed by a series of cascaded DSPs to perform the final addition  
module mult384x64(input clk,
                  input ce,
                  input sclr,
                  input  [383:0] a,
                  input  [63:0]  b,
                  input  [447:0] c,
                  output [447:0] result); //result + extra carry

    wire [127:0] p [5:0];
    wire [383:0] A, B;    
    wire carryout;
    
    genvar i;
    generate
    for(i=0; i<6; i=i+1) begin
        madd64 madd64_inst(clk, ce, sclr,
                           a[64*i + 63: i*64],
                           b,
                           c[64*i + 63: i*64],
                           p[i]);        
    end
    
    for(i=1; i<6; i=i+1) begin
        assign A[64*(i-1) + 63 : 64*(i-1)] = p[i-1][127:64]; 
        assign B[64*(i-1) + 63 : 64*(i-1)] = p[i][63:0];
    end
    
    assign A[383:320] = p[5][127:64];
    assign B[383:320] = c[447:384];
    
    endgenerate    
    
    addsub384 add384_inst(clk,
                          ce,
                          sclr,
                          1'b0,
                          A, B,
                          result[447:64],
                          carryout);
    
    assign result[63:0] = p[0][63:0];
    
endmodule

             
module addsub384(input clk,
              input ce,
              input sclr,
              input subtract, //0 - addition, 1 - subtraction
              input [383:0] A, B,
              output [383:0] P,
              output CARRYOUT);

//this modules calculates the sum/subtraction of two 384bit numbers
//be aware the this is not fully pipilined as for this usecase is not required (no extra inputs are fed until final result is done)
//if pipeline is needed, than each output must pe delayed by a level of registers
//in this current implementation a new output takes at most 9 cycles to pe computed

wire [8:1] CARRY;
wire [29:0] Ai [7:0];
wire [17:0] Bi [7:0];
wire [47:0] Ci [7:0];

assign CARRYOUT = CARRY[8];

genvar i;
generate
for(i=0; i<8;i=i+1) begin
    
    assign Ci[i] = A[48*i + 47 : 48*i];
    assign Ai[i] = B[48*i + 47 : 48*i + 18];
    assign Bi[i] = B[48*i + 17 : 48*i];
    
    if(i == 0) begin //first DSP doesn't need a carryin
        DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .AMULTSEL("A"),                    // Selects A input to multiplier (A, AD)
      .A_INPUT("DIRECT"),                // Selects A input source, "DIRECT" (A port) or "CASCADE" (ACIN port)
      .BMULTSEL("B"),                    // Selects B input to multiplier (AD, B)
      .B_INPUT("DIRECT"),                // Selects B input source, "DIRECT" (B port) or "CASCADE" (BCIN port)
      .PREADDINSEL("A"),                 // Selects input to pre-adder (A, B)
      .RND(48'h000000000000),            // Rounding Constant
      .USE_MULT("NONE"),             // Select multiplier usage (DYNAMIC, MULTIPLY, NONE)
      .USE_SIMD("ONE48"),                // SIMD selection (FOUR12, ONE48, TWO24)
      .USE_WIDEXOR("FALSE"),             // Use the Wide XOR function (FALSE, TRUE)
      .XORSIMD("XOR24_48_96"),           // Mode of operation for the Wide XOR (XOR12, XOR24_48_96)
      // Pattern Detector Attributes: Pattern Detection Configuration
      .AUTORESET_PATDET("NO_RESET"),     // NO_RESET, RESET_MATCH, RESET_NOT_MATCH
      .AUTORESET_PRIORITY("RESET"),      // Priority of AUTORESET vs. CEP (CEP, RESET).
      .MASK(48'h3fffffffffff),           // 48-bit mask value for pattern detect (1=ignore)
      .PATTERN(48'h000000000000),        // 48-bit pattern match for pattern detect
      .SEL_MASK("MASK"),                 // C, MASK, ROUNDING_MODE1, ROUNDING_MODE2
      .SEL_PATTERN("PATTERN"),           // Select pattern value (C, PATTERN)
      .USE_PATTERN_DETECT("NO_PATDET"),  // Enable pattern detect (NO_PATDET, PATDET)
      // Programmable Inversion Attributes: Specifies built-in programmable inversion on specific pins
      .IS_ALUMODE_INVERTED(4'b0000),     // Optional inversion for ALUMODE
      .IS_CARRYIN_INVERTED(1'b0),        // Optional inversion for CARRYIN
      .IS_CLK_INVERTED(1'b0),            // Optional inversion for CLK
      .IS_INMODE_INVERTED(5'b00000),     // Optional inversion for INMODE
      .IS_OPMODE_INVERTED(9'b000000000), // Optional inversion for OPMODE
      .IS_RSTALLCARRYIN_INVERTED(1'b0),  // Optional inversion for RSTALLCARRYIN
      .IS_RSTALUMODE_INVERTED(1'b0),     // Optional inversion for RSTALUMODE
      .IS_RSTA_INVERTED(1'b0),           // Optional inversion for RSTA
      .IS_RSTB_INVERTED(1'b0),           // Optional inversion for RSTB
      .IS_RSTCTRL_INVERTED(1'b0),        // Optional inversion for RSTCTRL
      .IS_RSTC_INVERTED(1'b0),           // Optional inversion for RSTC
      .IS_RSTD_INVERTED(1'b0),           // Optional inversion for RSTD
      .IS_RSTINMODE_INVERTED(1'b0),      // Optional inversion for RSTINMODE
      .IS_RSTM_INVERTED(1'b0),           // Optional inversion for RSTM
      .IS_RSTP_INVERTED(1'b0),           // Optional inversion for RSTP
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(1),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(0),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(CARRY[i+1]),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P[48*i + 47 : 48*i]),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(1'b0),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(48'b0),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE({2'b00, subtract, subtract}),               // 4-bit input: ALU control
      .CARRYINSEL(3'b000),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000110011),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(Ai[i]),                           // 30-bit input: A data
      .B(Bi[i]),                           // 18-bit input: B data
      .C(Ci[i]),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(ce),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(1'b0),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(sclr),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(1'b0),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
    end
    else if(i > 0 && i < 7) begin
    
    DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .AMULTSEL("A"),                    // Selects A input to multiplier (A, AD)
      .A_INPUT("DIRECT"),                // Selects A input source, "DIRECT" (A port) or "CASCADE" (ACIN port)
      .BMULTSEL("B"),                    // Selects B input to multiplier (AD, B)
      .B_INPUT("DIRECT"),                // Selects B input source, "DIRECT" (B port) or "CASCADE" (BCIN port)
      .PREADDINSEL("A"),                 // Selects input to pre-adder (A, B)
      .RND(48'h000000000000),            // Rounding Constant
      .USE_MULT("NONE"),             // Select multiplier usage (DYNAMIC, MULTIPLY, NONE)
      .USE_SIMD("ONE48"),                // SIMD selection (FOUR12, ONE48, TWO24)
      .USE_WIDEXOR("FALSE"),             // Use the Wide XOR function (FALSE, TRUE)
      .XORSIMD("XOR24_48_96"),           // Mode of operation for the Wide XOR (XOR12, XOR24_48_96)
      // Pattern Detector Attributes: Pattern Detection Configuration
      .AUTORESET_PATDET("NO_RESET"),     // NO_RESET, RESET_MATCH, RESET_NOT_MATCH
      .AUTORESET_PRIORITY("RESET"),      // Priority of AUTORESET vs. CEP (CEP, RESET).
      .MASK(48'h3fffffffffff),           // 48-bit mask value for pattern detect (1=ignore)
      .PATTERN(48'h000000000000),        // 48-bit pattern match for pattern detect
      .SEL_MASK("MASK"),                 // C, MASK, ROUNDING_MODE1, ROUNDING_MODE2
      .SEL_PATTERN("PATTERN"),           // Select pattern value (C, PATTERN)
      .USE_PATTERN_DETECT("NO_PATDET"),  // Enable pattern detect (NO_PATDET, PATDET)
      // Programmable Inversion Attributes: Specifies built-in programmable inversion on specific pins
      .IS_ALUMODE_INVERTED(4'b0000),     // Optional inversion for ALUMODE
      .IS_CARRYIN_INVERTED(1'b0),        // Optional inversion for CARRYIN
      .IS_CLK_INVERTED(1'b0),            // Optional inversion for CLK
      .IS_INMODE_INVERTED(5'b00000),     // Optional inversion for INMODE
      .IS_OPMODE_INVERTED(9'b000000000), // Optional inversion for OPMODE
      .IS_RSTALLCARRYIN_INVERTED(1'b0),  // Optional inversion for RSTALLCARRYIN
      .IS_RSTALUMODE_INVERTED(1'b0),     // Optional inversion for RSTALUMODE
      .IS_RSTA_INVERTED(1'b0),           // Optional inversion for RSTA
      .IS_RSTB_INVERTED(1'b0),           // Optional inversion for RSTB
      .IS_RSTCTRL_INVERTED(1'b0),        // Optional inversion for RSTCTRL
      .IS_RSTC_INVERTED(1'b0),           // Optional inversion for RSTC
      .IS_RSTD_INVERTED(1'b0),           // Optional inversion for RSTD
      .IS_RSTINMODE_INVERTED(1'b0),      // Optional inversion for RSTINMODE
      .IS_RSTM_INVERTED(1'b0),           // Optional inversion for RSTM
      .IS_RSTP_INVERTED(1'b0),           // Optional inversion for RSTP
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(1),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(0),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(CARRY[i+1]),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT(),             // 4-bit output: Carry
      .P(P[48*i + 47 : 48*i]),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(CARRY[i]),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(48'b0),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE({2'b00, subtract, subtract}),               // 4-bit input: ALU control
      .CARRYINSEL(3'b010),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000110011),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(Ai[i]),                           // 30-bit input: A data
      .B(Bi[i]),                           // 18-bit input: B data
      .C(Ci[i]),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(ce),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(1'b0),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(sclr),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(1'b0),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
   );
   
   end
   else begin
   
   wire [2:0] TEMP_CARRY;
   
   DSP48E2 #(
      // Feature Control Attributes: Data Path Selection
      .AMULTSEL("A"),                    // Selects A input to multiplier (A, AD)
      .A_INPUT("DIRECT"),                // Selects A input source, "DIRECT" (A port) or "CASCADE" (ACIN port)
      .BMULTSEL("B"),                    // Selects B input to multiplier (AD, B)
      .B_INPUT("DIRECT"),                // Selects B input source, "DIRECT" (B port) or "CASCADE" (BCIN port)
      .PREADDINSEL("A"),                 // Selects input to pre-adder (A, B)
      .RND(48'h000000000000),            // Rounding Constant
      .USE_MULT("NONE"),             // Select multiplier usage (DYNAMIC, MULTIPLY, NONE)
      .USE_SIMD("ONE48"),                // SIMD selection (FOUR12, ONE48, TWO24)
      .USE_WIDEXOR("FALSE"),             // Use the Wide XOR function (FALSE, TRUE)
      .XORSIMD("XOR24_48_96"),           // Mode of operation for the Wide XOR (XOR12, XOR24_48_96)
      // Pattern Detector Attributes: Pattern Detection Configuration
      .AUTORESET_PATDET("NO_RESET"),     // NO_RESET, RESET_MATCH, RESET_NOT_MATCH
      .AUTORESET_PRIORITY("RESET"),      // Priority of AUTORESET vs. CEP (CEP, RESET).
      .MASK(48'h3fffffffffff),           // 48-bit mask value for pattern detect (1=ignore)
      .PATTERN(48'h000000000000),        // 48-bit pattern match for pattern detect
      .SEL_MASK("MASK"),                 // C, MASK, ROUNDING_MODE1, ROUNDING_MODE2
      .SEL_PATTERN("PATTERN"),           // Select pattern value (C, PATTERN)
      .USE_PATTERN_DETECT("NO_PATDET"),  // Enable pattern detect (NO_PATDET, PATDET)
      // Programmable Inversion Attributes: Specifies built-in programmable inversion on specific pins
      .IS_ALUMODE_INVERTED(4'b0000),     // Optional inversion for ALUMODE
      .IS_CARRYIN_INVERTED(1'b0),        // Optional inversion for CARRYIN
      .IS_CLK_INVERTED(1'b0),            // Optional inversion for CLK
      .IS_INMODE_INVERTED(5'b00000),     // Optional inversion for INMODE
      .IS_OPMODE_INVERTED(9'b000000000), // Optional inversion for OPMODE
      .IS_RSTALLCARRYIN_INVERTED(1'b0),  // Optional inversion for RSTALLCARRYIN
      .IS_RSTALUMODE_INVERTED(1'b0),     // Optional inversion for RSTALUMODE
      .IS_RSTA_INVERTED(1'b0),           // Optional inversion for RSTA
      .IS_RSTB_INVERTED(1'b0),           // Optional inversion for RSTB
      .IS_RSTCTRL_INVERTED(1'b0),        // Optional inversion for RSTCTRL
      .IS_RSTC_INVERTED(1'b0),           // Optional inversion for RSTC
      .IS_RSTD_INVERTED(1'b0),           // Optional inversion for RSTD
      .IS_RSTINMODE_INVERTED(1'b0),      // Optional inversion for RSTINMODE
      .IS_RSTM_INVERTED(1'b0),           // Optional inversion for RSTM
      .IS_RSTP_INVERTED(1'b0),           // Optional inversion for RSTP
      // Register Control Attributes: Pipeline Register Configuration
      .ACASCREG(1),                      // Number of pipeline stages between A/ACIN and ACOUT (0-2)
      .ADREG(0),                         // Pipeline stages for pre-adder (0-1)
      .ALUMODEREG(0),                    // Pipeline stages for ALUMODE (0-1)
      .AREG(1),                          // Pipeline stages for A (0-2)
      .BCASCREG(1),                      // Number of pipeline stages between B/BCIN and BCOUT (0-2)
      .BREG(1),                          // Pipeline stages for B (0-2)
      .CARRYINREG(0),                    // Pipeline stages for CARRYIN (0-1)
      .CARRYINSELREG(0),                 // Pipeline stages for CARRYINSEL (0-1)
      .CREG(1),                          // Pipeline stages for C (0-1)
      .DREG(0),                          // Pipeline stages for D (0-1)
      .INMODEREG(0),                     // Pipeline stages for INMODE (0-1)
      .MREG(0),                          // Multiplier pipeline stages (0-1)
      .OPMODEREG(1),                     // Pipeline stages for OPMODE (0-1)
      .PREG(1)                           // Number of pipeline stages for P (0-1)
   )
   DSP48E2_inst (
      // Cascade outputs: Cascade Ports
      .ACOUT(),                   // 30-bit output: A port cascade
      .BCOUT(),                   // 18-bit output: B cascade
      .CARRYCASCOUT(),     // 1-bit output: Cascade carry
      .MULTSIGNOUT(),       // 1-bit output: Multiplier sign cascade
      .PCOUT(),                   // 48-bit output: Cascade output
      // Control outputs: Control Inputs/Status Bits
      .OVERFLOW(),             // 1-bit output: Overflow in add/acc
      .PATTERNBDETECT(), // 1-bit output: Pattern bar detect
      .PATTERNDETECT(),   // 1-bit output: Pattern detect
      .UNDERFLOW(),           // 1-bit output: Underflow in add/acc
      // Data outputs: Data Ports
      .CARRYOUT({CARRY[i+1], TEMP_CARRY}),             // 4-bit output: Carry
      .P(P[48*i + 47 : 48*i]),                           // 48-bit output: Primary data
      .XOROUT(),                 // 8-bit output: XOR data
      // Cascade inputs: Cascade Ports
      .ACIN(30'b0),                     // 30-bit input: A cascade data
      .BCIN(18'b0),                     // 18-bit input: B cascade
      .CARRYCASCIN(CARRY[i]),       // 1-bit input: Cascade carry
      .MULTSIGNIN(1'b0),         // 1-bit input: Multiplier sign cascade
      .PCIN(48'b0),                     // 48-bit input: P cascade
      // Control inputs: Control Inputs/Status Bits
      .ALUMODE({2'b00, subtract, subtract}),               // 4-bit input: ALU control
      .CARRYINSEL(3'b010),         // 3-bit input: Carry select
      .CLK(clk),                       // 1-bit input: Clock
      .INMODE(5'b0),                 // 5-bit input: INMODE control
      .OPMODE(9'b000110011),                 // 9-bit input: Operation mode
      // Data inputs: Data Ports
      .A(Ai[i]),                           // 30-bit input: A data
      .B(Bi[i]),                           // 18-bit input: B data
      .C(Ci[i]),                           // 48-bit input: C data
      .CARRYIN(1'b0),               // 1-bit input: Carry-in
      .D(27'b0),                           // 27-bit input: D data
      // Reset/Clock Enable inputs: Reset/Clock Enable Inputs
      .CEA1(1'b0),                     // 1-bit input: Clock enable for 1st stage AREG
      .CEA2(ce),                     // 1-bit input: Clock enable for 2nd stage AREG
      .CEAD(1'b0),                     // 1-bit input: Clock enable for ADREG
      .CEALUMODE(1'b0),           // 1-bit input: Clock enable for ALUMODE
      .CEB1(1'b0),                     // 1-bit input: Clock enable for 1st stage BREG
      .CEB2(ce),                     // 1-bit input: Clock enable for 2nd stage BREG
      .CEC(ce),                       // 1-bit input: Clock enable for CREG
      .CECARRYIN(1'b0),           // 1-bit input: Clock enable for CARRYINREG
      .CECTRL(ce),                 // 1-bit input: Clock enable for OPMODEREG and CARRYINSELREG
      .CED(1'b0),                       // 1-bit input: Clock enable for DREG
      .CEINMODE(1'b0),             // 1-bit input: Clock enable for INMODEREG
      .CEM(1'b0),                       // 1-bit input: Clock enable for MREG
      .CEP(ce),                       // 1-bit input: Clock enable for PREG
      .RSTA(sclr),                     // 1-bit input: Reset for AREG
      .RSTALLCARRYIN(1'b0),   // 1-bit input: Reset for CARRYINREG
      .RSTALUMODE(1'b0),         // 1-bit input: Reset for ALUMODEREG
      .RSTB(sclr),                     // 1-bit input: Reset for BREG
      .RSTC(sclr),                     // 1-bit input: Reset for CREG
      .RSTCTRL(sclr),               // 1-bit input: Reset for OPMODEREG and CARRYINSELREG
      .RSTD(1'b0),                     // 1-bit input: Reset for DREG and ADREG
      .RSTINMODE(1'b0),           // 1-bit input: Reset for INMODEREG
      .RSTM(1'b0),                     // 1-bit input: Reset for MREG
      .RSTP(sclr)                      // 1-bit input: Reset for PREG
    );
    
    end

end

endgenerate
              
endmodule             