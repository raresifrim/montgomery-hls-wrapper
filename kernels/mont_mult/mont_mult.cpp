#include "mont_mult.h"
/*
Data Flow Stream will be implemented as below:
                    _____________
                    |             |<----- Input Vector from Global Memory
                    |  read_input |       __
                    |_____________|----->|  |
                     _____________       |  | inStream
                    |             |<-----|__|
                    | rtl_model   |       __
                    |_____________|----->|  |
                     _____________       |  | outStream
                    |              |<----|__|
                    | write_result |
                    |______________|-----> Output result to Global Memory
*/

//define C function for rtl_model
//uncomment this line when using Verilog RTL model
//void rtl_model(ap_uint<384> a, ap_uint<384> b, ap_uint<384>& result);

// Read Data from Global Memory and write into Stream inStream
static void read_input(ap_uint<384>* in, hls::stream<ap_uint<384>>& inStream, int size) {
// Auto-pipeline is going to apply pipeline to this loop
mem_rd:
    for (int i = 0; i < size; i++) {
        // Blocking write command to inStream
        inStream << in[i];
    }
}

// Read Input data from inStream and write the result into outStream
static void compute_mm(hls::stream<ap_uint<384>>& inStream_X,
                       hls::stream<ap_uint<384>>& inStream_Y,
                       hls::stream<ap_uint<384>>& outStream, int size) {
// Auto-pipeline is going to apply pipeline to this loop
execute:
    for (int i = 0; i < size; i++) {
    //uncomment below pragma when Verilog RTL model is used
    //#pragma HLS PIPELINE OFF //cannot use ap_ctrl_chain in pipeline region
        ap_uint<384> result = 0;
        rtl_model(inStream_X.read(), inStream_Y.read(), result);
        outStream << result;
    }
}

// Read result from outStream and write the result to Global Memory
static void write_result(ap_uint<384>* out, hls::stream<ap_uint<384>>& outStream, int size) {
// Auto-pipeline is going to apply pipeline to this loop
mem_wr:
    for (int i = 0; i < size; i++) {
        // Blocking read command to inStream
        out[i] = outStream.read();
    }
}


void mont_mult(unsigned int size, ap_uint<384>* a, ap_uint<384>* b, ap_uint<384>* result){

        #pragma HLS INTERFACE m_axi port=a bundle=gmem_a num_write_outstanding=32 max_write_burst_length=64 num_read_outstanding=32 max_read_burst_length=64 offset=slave
        #pragma HLS INTERFACE m_axi port=b bundle=gmem_b num_write_outstanding=32 max_write_burst_length=64 num_read_outstanding=32 max_read_burst_length=64 offset=slave
        #pragma HLS INTERFACE m_axi port=result bundle=gmem_result num_write_outstanding=32 max_write_burst_length=64 num_read_outstanding=32 max_read_burst_length=64 offset=slave
        
        #pragma HLS INTERFACE s_axilite port = a bundle = control
        #pragma HLS INTERFACE s_axilite port = b bundle = control
        #pragma HLS INTERFACE s_axilite port = result bundle = control
        #pragma HLS INTERFACE s_axilite port = size bundle = control
        #pragma HLS INTERFACE s_axilite port = return bundle = control

        static hls::stream<ap_uint<384>> inStream_A("input_stream_A");
        static hls::stream<ap_uint<384>> inStream_B("input_stream_B");
        static hls::stream<ap_uint<384>> outStream("output_stream");
        #pragma HLS STREAM variable = inStream_A depth = 8 //depth of 8 should be enough
        #pragma HLS STREAM variable = inStream_B depth = 8 //as the multiplier takes half of us to complete as new job
        #pragma HLS STREAM variable = outStream depth = 8

        #pragma HLS dataflow
        // dataflow pragma instruct compiler to run following three APIs in parallel
        read_input(a, inStream_A, size);
        read_input(b, inStream_B, size);
        compute_mm(inStream_A, inStream_B, outStream, size);
        write_result(result, outStream, size);
}