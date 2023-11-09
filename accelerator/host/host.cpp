#include "xcl2.hpp"
#include <ap_int.h>
#include <iostream>
#include <fstream>
#include <vector>
#include <new>
#include <algorithm>
#include <cstdlib>
#include <iterator>
#include <string>
#include <thread>
#include <unistd.h>
#include <iomanip>
#include <boost/algorithm/hex.hpp>
#include <regex> 

#include "xrt/xrt_device.h"
#include <sys/time.h>

using namespace std;

inline int tvdiff(struct timeval *tv0, struct timeval *tv1)
{
	return (tv1->tv_sec - tv0->tv_sec) * 1000000 + (tv1->tv_usec - tv0->tv_usec);
}

typedef struct {
    cl::Kernel mmm_kernel;
    cl::CommandQueue queue;
    cl::Context context;
    cl::Buffer buffer_iMMa;
    cl::Buffer buffer_iMMb;
    cl::Buffer buffer_oMM;
	cl::Device device;
	cl::Program program;
} KernelQueue;

KernelQueue kq;

typedef struct{
	double latency; //seconds for 1M ops
	double topps; //throughput in ops/s
	double tmbps; //throughput MB/s
	double power; //in Watts
} bench_struct;

vector<ap_uint<384>> a;
vector<ap_uint<384>> b;
vector<ap_uint<384>> c;

ap_uint<384>* mma_input;
ap_uint<384>* mmb_input;
ap_uint<384>* mmo_output;

//we define the XRT device object globally 
//as we need to query it for power consumption regulary
//the device index is retrieved by running xbutil examine 
auto device = xrt::device("0000:03:00.1"); 

//this is the total number of test vectors available in our testbench file
#define TEST_VECTORS 1000000

//functyion declarations
void init_data_mont_mult();
bool verify_mont_mult(ap_uint<384> *results, vector<ap_uint<384>> actual_mont, unsigned int batch_pos, unsigned int BATCH_SIZE);
string init_kernel(const char *argv);
void buffalloc_kernel(unsigned int BATCH_SIZE);
void warm_up_kernel();
bench_struct benchmark_kernel(unsigned int NUM_BATCH, unsigned int BATCH_SIZE, double base_power);

//init test vectors with available testbench
void init_data_mont_mult(){
	cout << "READING TEST VECTORS" << endl;
	ifstream myfile("testbench.txt");
	//we load all test vectors at once
	for(unsigned int i=0; i < TEST_VECTORS; i++){
		string mystring;
		myfile>>mystring;
		a.push_back(ap_uint<384>(mystring.c_str()));
		myfile>>mystring;
		b.push_back(ap_uint<384>(mystring.c_str()));
		myfile>>mystring;
		c.push_back(ap_uint<384>(mystring.c_str()));
	}
}

bool verify_mont_mult(ap_uint<384> *results, vector<ap_uint<384>> actual_mont, unsigned int batch_pos, unsigned int BATCH_SIZE){
	bool match = true;
	//we compare results per individual batch
	ap_uint<384> M = ap_uint<384>("0x1a0111ea397fe69a4b1ba7b6434bacd764774b84f38512bf6730d2a0f6b0f6241eabfffeb153ffffb9feffffffffaaab");
	ap_uint<384> R_INV = ap_uint<384>("0x14fec701e8fb0ce9ed5e64273c4f538b1797ab1458a88de9343ea97914956dc87fe11274d898fafbf4d38259380b4820");
	for (unsigned int i = 0; i < BATCH_SIZE; i++)
	{
		//results in Montgomery domain my differ when we have an overflow case
		//cout << hex << results[i] << " vs " << actual_mont[batch_pos*BATCH_SIZE + i] << endl;
		if (results[i] != actual_mont[batch_pos*BATCH_SIZE + i])
		{
			//but as R>4M we can check if results converted back in normal field match, thus avoiding final subtraction
			ap_uint<384> final_result = (results[i] * R_INV) % M;
			ap_uint<384> final_mont = (actual_mont[batch_pos*BATCH_SIZE + i] * R_INV) % M;
			//cout << "Trying to check result in field domain:" <<  hex << final_result << " vs " << final_mont << endl;
			if(final_result != final_mont){
			    match = false;
			    break;
			}
		}
	}
	return match;
}


string init_kernel(const char *argv){
	// Read FPGA binary file
	auto binaryFile = argv;
	cl_int err;

	//prepare device and kernels for benchmarking
	vector<cl::Device> devices = xcl::get_xil_devices();
	kq.device = devices[0];

	//read current power before any file load
	cout << "device electrical info ====================================\n";
	string json(device.get_info<xrt::info::device::electrical>());
	regex regexp("\"power_consumption_watts\": \"(([0-9]*[.])?[0-9]+)\""); //regex pattern to match power info in json string
	smatch match;
	string power_consumption("N/A");
	if(std::regex_search(json, match, regexp))
		power_consumption = match[1];
    cout << "Power consumption (Watts) before run: " << power_consumption << endl;

	// Creating Context and Command Queue for selected Device
	kq.context = cl::Context(kq.device, NULL, NULL, NULL, &err);
	kq.queue = cl::CommandQueue(kq.context, kq.device, CL_QUEUE_OUT_OF_ORDER_EXEC_MODE_ENABLE | CL_QUEUE_PROFILING_ENABLE, &err);

	string devName = kq.device.getInfo<CL_DEVICE_NAME>();
	printf("Found Device=%s\n", devName.c_str());

	cl::Program::Binaries xclBins = xcl::import_binary_file(binaryFile);
	//handle case when multiple boards are present in the system
	//push only our selected device
	devices.clear();
	devices.push_back(kq.device);

	kq.program = cl::Program(kq.context, devices, xclBins, NULL, &err);

	kq.mmm_kernel = cl::Kernel(kq.program, "mont_mult", &err);
	
	cout << "Kernel has been created" << endl;

	return power_consumption;
}


void buffalloc_kernel(unsigned int BATCH_SIZE){

	kq.buffer_iMMa = cl::Buffer(kq.context,
			 	CL_MEM_ALLOC_HOST_PTR,
				sizeof(ap_uint<384>) * BATCH_SIZE, NULL);

	kq.buffer_iMMb = cl::Buffer(kq.context,
				CL_MEM_ALLOC_HOST_PTR, 
				sizeof(ap_uint<384>) * BATCH_SIZE, NULL);


	kq.buffer_oMM = cl::Buffer(kq.context,
				CL_MEM_ALLOC_HOST_PTR,
				sizeof(ap_uint<384>) * BATCH_SIZE, NULL);

	kq.mmm_kernel.setArg(0, BATCH_SIZE);
	kq.mmm_kernel.setArg(1, kq.buffer_iMMa);
	kq.mmm_kernel.setArg(2, kq.buffer_iMMb);
	kq.mmm_kernel.setArg(3, kq.buffer_oMM);

	mma_input = (ap_uint<384>*)kq.queue.enqueueMapBuffer(kq.buffer_iMMa, CL_TRUE, CL_MAP_WRITE, 0, sizeof(ap_uint<384>) * BATCH_SIZE, NULL, NULL);
	mmb_input = (ap_uint<384>*)kq.queue.enqueueMapBuffer(kq.buffer_iMMb, CL_TRUE, CL_MAP_WRITE, 0, sizeof(ap_uint<384>) * BATCH_SIZE, NULL, NULL);
	mmo_output = (ap_uint<384>*)kq.queue.enqueueMapBuffer(kq.buffer_oMM, CL_TRUE, CL_MAP_READ, 0, sizeof(ap_uint<384>) * BATCH_SIZE, NULL, NULL);
}


void warm_up_kernel(){
	cout << "Performing warm-up on 100 batches of 10k elements" << endl;
	
	unsigned int NUM_BATCH = 100;
	unsigned int BATCH_SIZE = 10000;

	buffalloc_kernel(BATCH_SIZE);

	struct timeval start_time, end_time;
	gettimeofday(&start_time, 0);
	
	for(unsigned int i=0; i< NUM_BATCH; i++){
		copy(a.begin()+i*BATCH_SIZE, a.begin()+(i+1)*BATCH_SIZE, mma_input);
		copy(b.begin()+i*BATCH_SIZE, b.begin()+(i+1)*BATCH_SIZE, mmb_input);

		kq.queue.enqueueMigrateMemObjects({kq.buffer_iMMa, kq.buffer_iMMb}, 0 /* 0 means from host*/);
		kq.queue.finish();

		kq.queue.enqueueTask(kq.mmm_kernel);
		kq.queue.finish();

		kq.queue.enqueueMigrateMemObjects({kq.buffer_oMM}, CL_MIGRATE_MEM_OBJECT_HOST);
		kq.queue.finish();

		// Compare the device results with software results and jump to next batch
		if(!verify_mont_mult(mmo_output, c, i, BATCH_SIZE)){
			cout << "FAILED WARM-UP: GOT INCORRECT RESULTS ON BATCH NUMBER " << i << "!" << endl;
			exit(EXIT_FAILURE);
		}
	}

	gettimeofday(&end_time, 0);
	cout << "Execution time for warm-up: " << tvdiff(&start_time, &end_time) / 1000.0 << "ms" << endl << endl;

	//perform buffer cleanup for test cases
	kq.queue.enqueueUnmapMemObject(kq.buffer_iMMa, mma_input);
	kq.queue.enqueueUnmapMemObject(kq.buffer_iMMb, mmb_input);
	kq.queue.enqueueUnmapMemObject(kq.buffer_oMM, mmo_output);
	kq.queue.finish();
}


bench_struct benchmark_kernel(unsigned int NUM_BATCH, unsigned int BATCH_SIZE, double base_power){
	cout << "Benchmarking MONT_MULT with " << BATCH_SIZE << " elements per batch" << endl;

	struct timeval start_time, end_time;
	
	bench_struct bench;
	bench.latency = 0;
	bench.power = 0;

	for(unsigned int i=0; i< NUM_BATCH; i++){
		cout << "Starting test run for batch number " << i+1 << endl;

		copy(a.begin()+i*BATCH_SIZE, a.begin()+(i+1)*BATCH_SIZE, mma_input);
		copy(b.begin()+i*BATCH_SIZE, b.begin()+(i+1)*BATCH_SIZE, mmb_input);

		//we display all messages here to not interfere with timing
		cout << "kernel start------" << endl;
		cout << "Copying data..." << endl;
		cout << "Launching Kernel..." << endl;

		gettimeofday(&start_time, 0);

		kq.queue.enqueueMigrateMemObjects({kq.buffer_iMMa, kq.buffer_iMMb}, 0 /* 0 means from host*/);
		kq.queue.finish();

		kq.queue.enqueueTask(kq.mmm_kernel);
		kq.queue.finish();

		kq.queue.enqueueMigrateMemObjects({kq.buffer_oMM}, CL_MIGRATE_MEM_OBJECT_HOST);
		kq.queue.finish();

		gettimeofday(&end_time, 0);

		cout << "Getting Results..." << endl;
		cout << "kernel end------" << endl;

		cout << "Execution time " << tvdiff(&start_time, &end_time) / 1000.0 << "ms" << endl;

		//read current power consumption
		string json(device.get_info<xrt::info::device::electrical>());
		regex regexp("\"power_consumption_watts\": \"(([0-9]*[.])?[0-9]+)\""); //regex pattern to match power info in json string
		smatch match;
		string power_consumption = "0";
		if(std::regex_search(json, match, regexp))
			power_consumption = match[1];
		//subtract base power to get kernel-only power overhead
		bench.power += stod(power_consumption) - base_power;

		bench.latency += tvdiff(&start_time, &end_time) / 1000.0;

		// Compare the device results with software results and jump to next batch
		if(!verify_mont_mult(mmo_output, c, i, BATCH_SIZE)){
			cout << "TEST FAILED! CANNOT BENCHMARK ON FAILED TEST!" << endl;
			exit(EXIT_FAILURE);
		} else {
			cout << endl << "TEST PASSED" << endl << endl;
		}
	}

	cout << "Average latency per batch of " << BATCH_SIZE << " elements: " << bench.latency/NUM_BATCH << " ms" << endl;
	double latency = bench.latency/1000; //convert to seconds
	bench.topps = ((NUM_BATCH*BATCH_SIZE)/latency);
	bench.tmbps = ((NUM_BATCH*BATCH_SIZE*384)/(8*1024*1024))/latency;
	bench.power /= NUM_BATCH;
	cout << "Throughput(MMM/s): " << bench.topps << " ops/s" << endl;
	cout << "Throughput(MB/s): " << bench.tmbps << " MB/s" << endl;
	cout << "Power consumption (Watts) during batch run: " << bench.power << " W" << endl << endl; 
	
	return bench;
}

int main(int argc, const char *argv[])
{
	if (argc != 2)
	{
		cout << "Usage: " << argv[0] << " <XCLBIN File>" << endl;
		return EXIT_FAILURE;
	}
	
	//init kernel, get base power consumption as string and convert it to double
	double base_power_consumption = stod(init_kernel(argv[1]));

	//initialize our local test vectors with the entire benchmark file content
	init_data_mont_mult();

	//perform a warm-up before actual benchmark
	warm_up_kernel();

	//we define 10 different testcase combinations from the 1000000 test vectors available
	const int test_cases = 5;
	const int test_runs = 10;
	unsigned int NUM_BATCH[test_cases] = {10, 5, 4, 2, 1};
	unsigned int BATCH_SIZE[test_cases] = {100000, 200000, 250000, 500000, 1000000};
	
	//start benchmarking each test case
	vector<bench_struct> benchmarks;
	for(int i=0; i<test_cases; i++){
		//allocate buffer space for current test case
		buffalloc_kernel(BATCH_SIZE[i]);
		
		bench_struct local_bench;
		local_bench.tmbps = 0;
		local_bench.topps = 0;
		local_bench.power = 0;
		
		for(int j=0; j<test_runs; j++){ //run each test case 10 times and get average values per test case
			bench_struct temp_bench = benchmark_kernel(NUM_BATCH[i], BATCH_SIZE[i], base_power_consumption);
			local_bench.tmbps += temp_bench.tmbps;
			local_bench.topps += temp_bench.topps;
			local_bench.power += temp_bench.power;
		}
		
		//compute average results per each test run
		local_bench.tmbps /= test_runs;
		local_bench.topps /= test_runs;
		local_bench.power /= test_runs;
		
		cout << "Average Throughput(MMM/s) per " << BATCH_SIZE[i] << " elements: " << local_bench.topps << "ops/s" << endl;
		cout << "Average Throughput(MB/s) per " << BATCH_SIZE[i] << " elements: " << local_bench.tmbps << " MB/s" << endl; 
		cout << "Average Power(W) per " << BATCH_SIZE[i] << " elements: " << local_bench.power << " W" << endl << endl; 
		
		//save average values for final benchmarks
		benchmarks.push_back(local_bench);

		kq.queue.enqueueUnmapMemObject(kq.buffer_iMMa, mma_input);
		kq.queue.enqueueUnmapMemObject(kq.buffer_iMMb, mmb_input);
		kq.queue.enqueueUnmapMemObject(kq.buffer_oMM, mmo_output);
		kq.queue.finish();
	}

	//compute average values over all test cases
	double mean_topps=0, mean_tmbps=0, mean_power=0;
	for(int i=0; i<test_cases; i++){
		mean_tmbps += benchmarks[i].tmbps;
		mean_topps += benchmarks[i].topps;
		mean_power += benchmarks[i].power;
	}

	mean_power /= test_cases;
	mean_topps /= test_cases;
	mean_tmbps /= test_cases;

	cout << "Mean Throughput(MMM/s) per entire benchmark: " << mean_topps << "ops/s" << endl;
	cout << "Mean Throughput(MB/s) per entire benchmark: " << mean_tmbps << " MB/s" << endl; 
	cout << "Mean Power(W) per entire benchmark: " << mean_power << " W" << endl << endl;
	
	//cleanup
	clReleaseMemObject(kq.buffer_iMMa.get());
	clReleaseMemObject(kq.buffer_iMMb.get());
	clReleaseMemObject(kq.buffer_oMM.get());
	clReleaseKernel(kq.mmm_kernel.get());
	clReleaseProgram(kq.program.get());
	clReleaseCommandQueue(kq.queue.get());
	clReleaseContext(kq.context.get()); 
	clReleaseDevice(kq.device.get());
	a.clear();
	b.clear();
	c.clear();

	return 0;
}
