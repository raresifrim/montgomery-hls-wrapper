#include "mont_mult.h"

void rtl_model(ap_uint<384> a, ap_uint<384> b, ap_uint<384>& result);

void mont_mult(unsigned int size, ap_uint<384>* a, ap_uint<384>* b, ap_uint<384>* result){

#pragma HLS INTERFACE m_axi port = a offset = slave bundle = gmem_a
#pragma HLS INTERFACE m_axi port = b offset = slave bundle = gmem_b
#pragma HLS INTERFACE m_axi port = result offset = slave bundle = gmem_result
#pragma HLS INTERFACE s_axilite port = a bundle = control
#pragma HLS INTERFACE s_axilite port = b bundle = control
#pragma HLS INTERFACE s_axilite port = result bundle = control
#pragma HLS INTERFACE s_axilite port = size bundle = control
#pragma HLS INTERFACE s_axilite port = return bundle = control

        for(unsigned int i=0; i < size; i++){
        #pragma HLS pipeline off //rtl blackbox with ap_ctrl_chain interface cannot be used in pipeline       
                ap_uint<384> z = 0;
                ap_uint<384> x = a[i];
                ap_uint<384> y = b[i];
                rtl_model(x, y, z);
                result[i] = z; 
        }
}