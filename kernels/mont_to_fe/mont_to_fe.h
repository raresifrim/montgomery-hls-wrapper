
#ifndef _MONT_TO_FE_H_
#define _MONT_TO_FE_H_

#include <iostream>
#include <fstream>
using namespace std;

#include <gmp.h> 
#define __gmp_const const

#include <ap_int.h>
#include <ap_axi_sdata.h>
#include <hls_stream.h>

void mont_to_fe(unsigned int size, ap_uint<384>* mont, ap_uint<384>* fe);

#endif
