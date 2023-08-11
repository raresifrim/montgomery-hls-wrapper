
#ifndef _FE_TO_MONT_H_
#define _FE_TO_MONT_H_

#include <iostream>
#include <fstream>
using namespace std;

#include <gmp.h> 
#define __gmp_const const

#include <ap_int.h>
#include <ap_axi_sdata.h>
#include <hls_stream.h>

void fe_to_mont(unsigned int size, ap_uint<384>* fe, ap_uint<384>* mont);

#endif
