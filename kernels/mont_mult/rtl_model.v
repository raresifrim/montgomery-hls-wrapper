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
    reg [63:0] carry_next = 0;
    reg [2:0] current_state;
    reg [2:0] counter_i = 0; //reg used for main loop counting
    reg [2:0] counter_j = 0; //reg used for input loop counting
    reg [2:0] counter_k = 0; //reg used for output loop counting
    reg [63:0] m; //reg that holds N_prime multiplication
    integer i=0;
    
    //comb logic for calculating temp mem address
    wire [3:0] i_plus_k; assign i_plus_k = counter_i + counter_k;
    wire [3:0] i_plus_6; assign i_plus_6 = counter_i + 4'h6;
    wire [8:0] i_shift_64; assign i_shift_64 = counter_i << 6;
    wire [8:0] j_shift_64; assign j_shift_64 = counter_j << 6;
    
    //will use only one karatsuba multiplier to process each word serial
    reg karat_start;
    wire karat_done; 
    reg [63:0] limb_a, limb_b;
    wire [127:0] limb_result;
    
    karatsuba64 k64(ap_clk, ap_rst, 
                    karat_start, 
                    limb_a, limb_b, 
                    karat_done,
                    limb_result);
    
    wire [64:0] carry;
    assign carry = temp[i_plus_k] + carry_next;

      
    always@(posedge ap_clk) begin
        if(ap_rst) begin
            current_state <= START;
            for(i=0; i<12; i=i+1)
                temp[i] <= 0;
            carry_next <= 0;
            counter_i <= 0;
            counter_j <= 0;
            counter_k <= 0;
            karat_start <= 0;
            areg <= 0;
            breg <= 0;
        end
        else if(ap_ce)
            case(current_state) //start algorithm on active ap_start and reset everything
                START: if(ap_start) begin
                    current_state <= LOOP_1;
                    carry_next <= 0;
                    counter_i <= 0;
                    counter_j <= 0;
                    counter_k <= 0;
                    karat_start <= 0;
                    for(i=0; i<12; i=i+1)
                        temp[i] <= 0;
                    areg <= a;
                    breg <= b;
                end
            
                LOOP_1: begin //this is the first inner loop of the algorithm
                    if(counter_i == 6)
                        current_state <= FINAL_REDUCTION;
                    else begin 
                    
                        karat_start <= (counter_j < 3'h6) | (counter_k == 3'h1); 
                        //here we run with two parallel counters
                        //first pushes all inputs
                        if(counter_j < 3'h6) begin //push all words one by one into the pipeline
                            limb_a <= areg >> j_shift_64;
                            limb_b <= breg >> i_shift_64;
                            counter_j <= counter_j + 1'b1;
                        end
                        
                        //second reads back all outputs in advance
                        if(counter_k < 3'h6) begin
                            if(karat_done) begin
                                {carry_next, temp[i_plus_k]} <= limb_result + carry;
                                counter_k <= counter_k + 1'b1;
                            end 
                            else begin
                                carry_next <= carry_next;
                                counter_k <= counter_k;
                            end
                            
                            //send inputs for computing m in advance
                            //when we have temp[i] prepared
                            if(counter_k == 3'h1) begin
                                limb_a <= temp[counter_i];
                                limb_b <= N_prime;
                            end
                            
                        end 
                        else begin
                            //prepare everything for next loop
                            current_state <= N_PRIME_STEP;
                            counter_j <= 0;
                            counter_k <= 0;
                            carry_next <= 0;
                            temp[i_plus_6] <= temp[i_plus_6] + carry_next;
                        end
                    end
                end
            
                
                N_PRIME_STEP: begin //wait for m to be calculated as we can't move further without it
                  //here we rely on the fact that the delay of the karatsuba multiplier
                  //is big enough so that we can reach this state before m is outputed
                  if(karat_done) begin
                    current_state <= LOOP_2;
                    m <= limb_result[63:0];
                  end  
                end
            
                
                LOOP_2: begin //this is the second inner loop of the algorithm
                    if(counter_k < 3'h6) begin
                        karat_start <= (counter_j < 4'h6); 
                        
                        if(counter_j < 3'h6) begin //push all words one by one into the pipeline
                            limb_a <= m;
                            limb_b <= N >> j_shift_64;
                            counter_j <= counter_j + 1'b1;
                        end
                        
                        //wait for results to be outputed one by one 
                        if(karat_done) begin
                            {carry_next, temp[i_plus_k]} <= limb_result + carry;
                            counter_k <= counter_k + 1'b1;
                        end 
                        else begin
                             carry_next <= carry_next;
                             counter_k <= counter_k;
                        end        
                    end
                    else begin
                        current_state <= LOOP_1;
                        counter_j <= 0;
                        counter_k <= 0;
                        counter_i <= counter_i + 1'b1;
                        carry_next <= 0;
                        temp[i_plus_6] <= temp[i_plus_6] + carry_next;
                    end 
                end
              
                FINAL_REDUCTION: begin
                    if(ap_continue)
                        current_state <= START;
                end
            
        endcase
    end
    
    assign result = current_state == FINAL_REDUCTION ? {temp[11], temp[10], temp[9], temp[8], temp[7], temp[6]} : 384'b0;
    
    assign ap_idle = ~ap_start;
    assign ap_ready = current_state == START;
    assign ap_done = current_state == FINAL_REDUCTION;
    assign result_valid = current_state == FINAL_REDUCTION;

endmodule

(* use_dsp = "yes" *)
module karatsuba64 #(
    parameter wI = 64,
    parameter wO = 2 * wI
)
(
    input ap_clk, ap_rst, 
    input ap_start, 
    input [wI-1:0] iX,
    input [wI-1:0] iY,
    output ap_done,
    output reg [wO-1:0] oO
);

localparam wI_pt = wI / 2;

reg [wI-1:0] X_reg;
reg [wI-1:0] Y_reg;

reg   [wI_pt-1:0] X_hi, X_lo;
reg   [wI_pt-1:0] Y_hi, Y_lo;

wire  [wI-1:0]    p1; //64bits
wire  [wI-1:0]    q1; //64bits
reg   [wI-1:0]    p2; //64bits
reg   [wI-1:0]    q2; //64bits
reg   [wI-1:0]    q3; //64bits
reg   [wI-1:0]    p3; //64bits
reg   [wI-1:0]    p4; //64bits
reg   [wI:0]      pq; //65bits
wire  [wI+1:0]    t1; //66bits
reg   [wI+1:0]    t2; //66bits
reg   [wI_pt:0]   r;  //33bits
reg   [wI_pt:0]   s;  //33bits
reg   [wI+1:0]    u;  //66bits
reg   [wI_pt+1:0] u2; //34bits
reg   [wI:0]      temp;  //65 bits

reg dly1 = 1'b0; reg dly2 = 1'b0;
reg dly3 = 1'b0; reg dly4 = 1'b0;
reg dly5 = 1'b0; reg dly6 = 1'b0;

wire kom1_done;
karatsuba32 kom1(ap_clk, ap_rst, dly2,
                      X_hi, Y_hi,
                      kom1_done,
                      p1);
                      
wire kom2_done;
karatsuba32 kom2(ap_clk, ap_rst, dly2,
                      X_lo, Y_lo,
                      kom2_done,
                      q1);
                      
//this one needs to be 33x33 instead of 32x32
//but we will make it 34x34 so that we split the inputs equaly
//and make use of the 17bit multiplier in a DSP 
wire kom3_done;
karatsuba32 #(.wI(34)) kom3(ap_clk, ap_rst, dly2,
                               {1'b0,r}, {1'b0,s},
                               kom3_done,
                               t1);

always@(posedge ap_clk) begin
    
    if(ap_rst) begin
        X_reg <= 0;
        Y_reg <= 0;
        dly1 <= 0; 
        dly2 <= 0;
        dly3 <= 0; 
        dly4 <= 0;
        dly5 <= 0;
        dly6 <= 0;
        r <= 0;
        s <= 0;
        X_hi <= 0;
        X_lo <= 0;
        Y_hi <= 0;
        Y_lo <= 0;
        p2 <= 0;
        q2 <= 0;
        p3 <= 0;
        q3 <= 0;
        p4 <= 0;
        t2 <= 0;
        u <= 0;
        u2 <= 0;
        temp <= 0;
    end
    else 
        if(ap_start) begin
           X_reg <= iX;
           Y_reg <= iY;
           dly1  <= 1'b1;
        end else dly1 <= 1'b0;
        
         {X_hi, X_lo} <= X_reg; 
         {Y_hi, Y_lo} <= Y_reg;
         r <= X_reg[wI-1:wI_pt] + X_reg[wI_pt-1:0];
         s <= Y_reg[wI-1:wI_pt] + Y_reg[wI_pt-1:0];
        
        //as all aditions are equal or smaller than 64 bits we can use the "+" operator directly
        //in order to let Vivado efficiently use the CARRY8 units for fast addition
        //third stage
        pq <= p1 + q1; //still a 64 bit addition
        t2 <= t1;
        {p2, q2} <= {p1, q1};
        
        //fourth stage
        u <= t2 - pq; //66bit subtraction
        {p3, q3} <= {p2, q2};
        
        //last operation
        //split into two stages in order to avoid a 128 bit addition
        temp <= q3 + {u[wI_pt-1:0], {wI_pt{1'b0}}};
        p4 <= p3;
        
        u2 <= u[wI+1 : wI_pt];
        oO <= {p4 + u2 + temp[wI], temp[wI-1:0]};
        
        //propagate ap_start to ap_done at last stage
        dly2  <= dly1;
        if(kom1_done & kom2_done & kom3_done)
             dly3 <= 1'b1;
        else dly3 <= 1'b0;
        dly4  <= dly3;
        dly5  <= dly4;
        dly6  <= dly5;
end

 //one input has arrived at last stage and can be read
 assign ap_done = dly6;
 

endmodule


//we need to define karatsuba_multiplier again for 32x32
//if we instantiated the main module directly for 32x32
//it would be recursively called until last bit 
//and we want the 16x16 multiplication to be implemented with DSPs directly
(* use_dsp = "yes" *)
module karatsuba32 #(
    parameter wI = 32,
    parameter wO = 2 * wI
)
(
    input ap_clk, ap_rst, ap_start,
    input   [wI-1:0]    iX,
    input   [wI-1:0]    iY,
    output ap_done,
    output reg [wO-1:0] oO
);

localparam wI_pt = wI / 2;

reg [wI-1:0] X_reg;
reg [wI-1:0] Y_reg;

reg   [wI_pt-1:0] X_hi, X_lo;
reg   [wI_pt-1:0] Y_hi, Y_lo;

reg   [wI-1:0]   p1; //32bits
reg   [wI-1:0]   q1; //32bits
reg   [wI-1:0]   p2; //32bits
reg   [wI-1:0]   q2; //32bits
reg   [wI:0]     pq; //64bits
reg   [wO-1:0]   pq2; //64bits
reg   [wI+1:0]   t1; //34bits
reg   [wI+1:0]   t2; //34bits
reg   [wI_pt:0]  r;  //17bits
reg   [wI_pt:0]  s;  //17bits
reg   [wI+1:0]   u;  //34bits

reg       dly1, dly2, dly3, dly4, dly5, dly6;

always@(posedge ap_clk) begin
    if(ap_rst) begin
        X_reg <= 0;
        Y_reg <= 0;
        dly1 <= 0; 
        dly2 <= 0;
        dly3 <= 0; 
        dly4 <= 0;
        dly5 <= 0;
        dly6 <= 0;
        r <= 0;
        s <= 0;
        X_hi <= 0;
        X_lo <= 0;
        Y_hi <= 0;
        Y_lo <= 0;
        p1 <= 0;
        q1 <= 0;
        p2 <= 0;
        q1 <= 0;
        t1 <= 0;
        t2 <= 0;
    end
    else begin
        if(ap_start) begin
           //if ap_start=1 => start next transaction and read inputs
           X_reg <= iX;
           Y_reg <= iY;
           dly1 <= 1'b1;
        end else dly1 <= 1'b0;
                
        //first stage
        {X_hi, X_lo} <= X_reg; 
        {Y_hi, Y_lo} <= Y_reg;
        r <= X_reg[wI-1:wI_pt] + X_reg[wI_pt-1:0];
        s <= Y_reg[wI-1:wI_pt] + Y_reg[wI_pt-1:0];
           
        //second stage
        //we rely on DSPs to calculate these 16x16 or 17x17 multiplications in one cycle
        p1 <= X_hi * Y_hi; //first multiplier
        q1 <= X_lo * Y_lo; //second multiplier
        t1 <= r * s;
        
        //as all aditions are equal or smaller than 64 bits we can use the "+" operator directly
        //in order to let Vivado efficiently use the CARRY8 units for fast addition
        //third stage
        pq <= p1 + q1;
        t2 <= t1;
        p2 <= p1;
        q2 <= q1;
        
        //fourth stage
        u <= t2 - pq;
        pq2 <= {p2, q2};
        
        //last stage
        oO <= pq2 + {u, {wI_pt{1'b0}}};
        
        //propagate ap_start to ap_done at last stage
        dly2  <= dly1;
        dly3  <= dly2;
        dly4  <= dly3;
        dly5  <= dly4;
        dly6  <= dly5; 
    end
end

 //one input has arrived at last stage and can be read
 assign ap_done = dly6;

endmodule