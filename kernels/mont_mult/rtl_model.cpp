#include <gmp.h> 
#define __gmp_const const
#include <ap_int.h>
//comment following line when using Verilog RTL model
#include "mont_mult.h"

//possible combinations of WORD_SIZE and NO_OF_ITERATIONS
//64 and 6
//32 and 12
//24 and 16
#define WORD_SIZE 64 //64/32/24
#define NO_OF_ITERATIONS 6 //6/12/16

void rtl_model(ap_uint<384> a, ap_uint<384> b, ap_uint<384>& result){
        #pragma HLS inline off
        
        ap_uint<WORD_SIZE> temp[NO_OF_ITERATIONS*2] = {0};
        ap_uint<384> N = ap_uint<384>("0x1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab");
        //uncomment N_prime based on WORD_SIZE
        ap_uint<64> N_prime = ap_uint<64>("0x89f3fffcfffcfffd");
        //ap_uint<32> N_prime = ap_uint<32>("0xfffcfffd");
        //ap_uint<24> N_prime = ap_uint<24>("0xfcfffd");

        ap_uint<WORD_SIZE*2> dsp_mul = 0;
        ap_uint<WORD_SIZE+1> carry_sum = 0;
        ap_uint<WORD_SIZE*2> hilo = 0;

        #pragma HLS bind_storage variable=temp type=RAM_S2P impl=LUTRAM latency=3 //decompose array in individual registers implemented in LUTRAM
        #pragma HLS array_partition variable=temp type=complete
        #pragma HLS bind_op variable=dsp_mul op=mul impl=dsp latency=4
        #pragma HLS bind_op variable=carry_sum op=add impl=dsp latency=4
        #pragma HLS bind_op variable=hilo op=add impl=dsp latency=4

        for(int i=0; i < NO_OF_ITERATIONS*2; i++){
               //manually set factor based on NO_OF_ITERATIONS
               #pragma HLS unroll factor=6
                temp[i] = 0;
        }

        //we deactivate pipeline on all loops as we cannot process any new inputs without unrolling the main loop
        //and unrolling the main loop consumes too much resources than we desire
        for (int i=0; i < NO_OF_ITERATIONS; i++){
                #pragma HLS pipeline off
                
                ap_uint<WORD_SIZE> carry = 0;
                for(int j=0; j < NO_OF_ITERATIONS; j++){
                #pragma HLS pipeline off
                        dsp_mul = a(j*WORD_SIZE + (WORD_SIZE-1), j*WORD_SIZE) * b(i*WORD_SIZE + (WORD_SIZE-1), i*WORD_SIZE);
                        carry_sum = temp[j+i] + carry;
                        hilo = dsp_mul + carry_sum;
                        temp[j+i] = hilo(WORD_SIZE-1,0);
                        carry = hilo(WORD_SIZE*2-1,WORD_SIZE);
                }

                temp[i+NO_OF_ITERATIONS] = temp[i+NO_OF_ITERATIONS] + carry;
                ap_uint<WORD_SIZE> m = temp[i] * N_prime;
                carry = 0;

                for(int j=0; j < NO_OF_ITERATIONS; j++){
                #pragma HLS pipeline off
                        dsp_mul = m * N(j*WORD_SIZE + (WORD_SIZE-1), j*WORD_SIZE);
                        carry_sum = temp[j+i] + carry;
                        hilo = dsp_mul + carry_sum;
                        temp[j+i] = hilo(WORD_SIZE-1,0);
                        carry = hilo(WORD_SIZE*2-1,WORD_SIZE);
                }

                temp[i+NO_OF_ITERATIONS] = temp[i+NO_OF_ITERATIONS] + carry;
        }



        for(int i=0; i < NO_OF_ITERATIONS; i++){
                //manually set factor based on NO_OF_ITERATIONS
                #pragma HLS unroll factor=6
                result(i*WORD_SIZE + (WORD_SIZE-1), i*WORD_SIZE) = temp[i + NO_OF_ITERATIONS];
        }
}