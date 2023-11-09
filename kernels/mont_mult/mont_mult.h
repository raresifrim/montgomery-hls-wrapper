
#ifndef _MONT_MULT_H_
#define _MONT_MULT_H_

#include <iostream>
#include <fstream>
using namespace std;

#include <gmp.h> 
#define __gmp_const const

#include <ap_int.h>
#include <ap_axi_sdata.h>
#include <hls_stream.h>

//x*y = z
void mont_mult(unsigned int size, ap_uint<384>* a, ap_uint<384>* b, ap_uint<384>* result);
//comment following line when using Verilog RTL model
//void rtl_model(ap_uint<384> a, ap_uint<384> b, ap_uint<384>& result);

#endif
