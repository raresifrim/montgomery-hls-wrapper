#include "mont_to_fe.h"

void rtl_model(ap_uint<384> a, ap_uint<384>& result);

void mont_to_fe(unsigned int size, ap_uint<384>* mont, ap_uint<384>* fe){

#pragma HLS INTERFACE m_axi port = fe offset = slave bundle = gmem_fe
#pragma HLS INTERFACE m_axi port = mont offset = slave bundle = gmem_mont
#pragma HLS INTERFACE s_axilite port = fe bundle = control
#pragma HLS INTERFACE s_axilite port = mont bundle = control
#pragma HLS INTERFACE s_axilite port = size bundle = control
#pragma HLS INTERFACE s_axilite port = return bundle = control

        for(unsigned int i=0; i < size; i++){
        #pragma HLS pipeline off //rtl blackbox with ap_ctrl_chain interface cannot be used in pipeline       
                ap_uint<384> field_element = 0;
                ap_uint<384> montgomery = mont[i];
                rtl_model(montgomery, field_element);
                fe[i] = field_element; 
        }
}