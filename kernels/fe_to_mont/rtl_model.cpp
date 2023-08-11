#include <gmp.h> 
#define __gmp_const const
#include <ap_int.h>

void rtl_model(ap_uint<384> a, ap_uint<384>& result){
	#pragma HLS inline off
    	#pragma HLS allocation operation instances=mul limit=1

	ap_uint<384> R2 = ap_uint<384>("0x11988fe592cae3aa9a793e85b519952d67eb88a9939d83c08de5476c4c95b6d50a76e6a609d104f1f4df1f341c341746");
        ap_uint<384> N = ap_uint<384>("0x1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab");
        ap_uint<64> N_prime = ap_uint<64>("0x89f3fffcfffcfffd");

        ap_uint<768> temp = 0;
        for (ap_uint<3> i=0; i < 6; i++){
                #pragma HLS pipeline off
                ap_uint<64> carry = 0;
                for(ap_uint<3> j=0; j < 6; j++){
			#pragma HLS pipeline
                	ap_uint<128> hilo = a(j*64 + 63, j*64) * R2(i*64 + 63, i*64) + temp((j+i)*64 + 63, (i+j)*64) + carry;
                        temp((j+i)*64 + 63, (i+j)*64) = hilo(63,0);
                        carry = hilo(127,64);
                }

                temp(384 + i*64 + 63, 384 + i*64) = temp(384 + i*64 + 63, 384 + i*64) + carry;

                ap_uint<64> m = temp(i*64 + 63, i*64) * N_prime;

                carry = 0;
                for(ap_uint<3> j=0; j < 6; j++){
			#pragma HLS pipeline
                        ap_uint<128> hilo = m * N(j*64 + 63, j*64) + temp((j+i)*64 + 63, (i+j)*64) + carry;
                        temp((j+i)*64 + 63, (i+j)*64) = hilo(63,0);
                        carry = hilo(127,64);
                }

                temp(384 + i*64 + 63, 384 + i*64) = temp(384 + i*64 + 63, 384 + i*64) + carry;
        }

        result = temp(767,384);

}
