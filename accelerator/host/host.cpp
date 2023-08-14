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

// This extension file is required for stream APIs
#include "CL/cl_ext_xilinx.h"

#include <sys/time.h>

inline int tvdiff(struct timeval *tv0, struct timeval *tv1)
{
	return (tv1->tv_sec - tv0->tv_sec) * 1000000 + (tv1->tv_usec - tv0->tv_usec);
}

#define TEST_RUNS 10

void init_data_mont_mult(std::vector<ap_uint<384>> &a,
			   		     std::vector<ap_uint<384>> &b)
{
	std::cout << "GENERATING " << TEST_RUNS << " TEST VECTORS" << std::endl;
	for(int i = 0; i < TEST_RUNS; i++){
		a.push_back(ap_uint<384>("0x14962FD97EC63D4CED9C4058C31782F21E3C01D65692F22D235664D97AAAA38325161FD16F864FCB6CCD29E427AF6005"));
		b.push_back(ap_uint<384>("0x11988fe592cae3aa9a793e85b519952d67eb88a9939d83c08de5476c4c95b6d50a76e6a609d104f1f4df1f341c341746"));
	}
}


void init_data_fe_to_mont(std::vector<ap_uint<384>> &a)
{
	std::cout << "GENERATING " << TEST_RUNS << " TEST VECTORS" << std::endl;
	for(int i = 0; i < TEST_RUNS; i++)
		a.push_back(ap_uint<384>("0x14962FD97EC63D4CED9C4058C31782F21E3C01D65692F22D235664D97AAAA38325161FD16F864FCB6CCD29E427AF6005"));
}


void init_data_mont_to_fe(std::vector<ap_uint<384>> &a)
{
	std::cout << "GENERATING " << TEST_RUNS << " TEST VECTORS" << std::endl;
	for(int i = 0; i < TEST_RUNS; i++)
		a.push_back(ap_uint<384>("0x0D447CE29CB5923C505ED1427730BB5D8A7535B98BD3E9154BF819B573331B78B93D68FF2E725C9339C13E272FAAD997"));
}


bool verify_fe_to_mont(ap_uint<384> *results)
{
	bool match = true;
	for (int i = 0; i < TEST_RUNS; i++)
	{
		//std::cout << std::hex << results[i] << " vs " << expected_results[i] << std::endl;
		if (results[i] != ap_uint<384>("0x0D447CE29CB5923C505ED1427730BB5D8A7535B98BD3E9154BF819B573331B78B93D68FF2E725C9339C13E272FAAD997"))
		{
			match = false;
			break;
		}
	}
	std::cout << std::endl << "TEST " << (match ? "PASSED" : "FAILED") << std::endl;
	return match;
}

bool verify_mont_to_fe(ap_uint<384> *results)
{
	bool match = true;
	for (int i = 0; i < TEST_RUNS; i++)
	{
		//std::cout << std::hex << results[i] << " vs " << expected_results[i] << std::endl;
		if (results[i] != ap_uint<384>("0x14962FD97EC63D4CED9C4058C31782F21E3C01D65692F22D235664D97AAAA38325161FD16F864FCB6CCD29E427AF6005"))
		{
			match = false;
			break;
		}
	}
	std::cout << std::endl << "TEST " << (match ? "PASSED" : "FAILED") << std::endl;
	return match;
}

bool verify_mont_mult(ap_uint<384> *results)
{
	bool match = true;
	for (int i = 0; i < TEST_RUNS; i++)
	{
		//std::cout << std::hex << results[i] << " vs " << expected_results[i] << std::endl;
		if (results[i] != ap_uint<384>("0x0D447CE29CB5923C505ED1427730BB5D8A7535B98BD3E9154BF819B573331B78B93D68FF2E725C9339C13E272FAAD997"))
		{
			match = false;
			break;
		}
	}
	std::cout << std::endl << "TEST " << (match ? "PASSED" : "FAILED") << std::endl;
	return match;
}

int benchmark(const char *argv)
{

	// Read FPGA binary file
	auto binaryFile = argv;
	bool match = true;
	struct timeval start_time, end_time;
	cl_int err;

	//prepare device and kernels for benchmarking
	std::vector<cl::Device> devices = xcl::get_xil_devices();
	cl::Device device = devices[1];
	// Creating Context and Command Queue for selected Device
	cl::Context context(device, NULL, NULL, NULL, &err);

	cl::CommandQueue q(context, device, CL_QUEUE_OUT_OF_ORDER_EXEC_MODE_ENABLE | CL_QUEUE_PROFILING_ENABLE, &err);

	std::string devName = device.getInfo<CL_DEVICE_NAME>();
	printf("Found Device=%s\n", devName.c_str());

	cl::Program::Binaries xclBins = xcl::import_binary_file(binaryFile);
	//handle case when multiple boards are present in the system
	//push only our selected device
	devices.clear();
	devices.push_back(device);

	cl::Program program(context, devices, xclBins, NULL, &err);

	cl::Kernel mont_to_fe(program, "mont_to_fe", &err);
	cl::Kernel fe_to_mont(program, "fe_to_mont", &err);
	cl::Kernel mont_mult(program, "mont_mult", &err);
	
	std::cout << "Kernels have been created" << std::endl;




	///////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
	//benchmarking fe_to_mont
	std::vector<ap_uint<384>> a;
	init_data_fe_to_mont(a);
	std::cout << "Benchmarking FE_TO_MONT with " << TEST_RUNS << " elements" << std::endl;

	// Allocate Buffer in Global Memory
	// Buffers are allocated using CL_MEM_USE_HOST_PTR for efficient memory and
	// Device-to-host communication

	cl::Buffer buffer_iF2M(context,
						   CL_MEM_ALLOC_HOST_PTR, // CL_MEM_WRITE_ONLY,
						   sizeof(ap_uint<384>) * TEST_RUNS, NULL);

	cl::Buffer buffer_oF2M(context,
						   CL_MEM_ALLOC_HOST_PTR, // CL_MEM_WRITE_ONLY,
						   sizeof(ap_uint<384>) * TEST_RUNS, NULL);

	fe_to_mont.setArg(0, TEST_RUNS);
	fe_to_mont.setArg(1, buffer_iF2M);
	fe_to_mont.setArg(2, buffer_oF2M);
	
	
	ap_uint<384>* f2m_input = (ap_uint<384>*)q.enqueueMapBuffer(buffer_iF2M, CL_TRUE, CL_MAP_WRITE, 0, sizeof(ap_uint<384>) * TEST_RUNS, NULL, NULL, &err);
	ap_uint<384>* f2m_output = (ap_uint<384>*)q.enqueueMapBuffer(buffer_oF2M, CL_TRUE, CL_MAP_READ, 0, sizeof(ap_uint<384>) * TEST_RUNS, NULL, NULL);
	
	std::copy(a.begin(), a.end(), f2m_input);
	
	std::cout << "kernel start------" << std::endl;
	std::cout << "Copying data..." << std::endl;
	gettimeofday(&start_time, 0);
	q.enqueueMigrateMemObjects({buffer_iF2M}, 0 /* 0 means from host*/);
	q.finish();

	std::cout << "Launching Kernel..." << std::endl;
	q.enqueueTask(fe_to_mont);
	q.finish();

	std::cout << "Getting Results..." << std::endl;
	q.enqueueMigrateMemObjects({buffer_oF2M}, CL_MIGRATE_MEM_OBJECT_HOST);
	q.finish();

	gettimeofday(&end_time, 0);
	std::cout << "kernel end------" << std::endl;

	std::cout << "Execution time " << tvdiff(&start_time, &end_time) / 1000.0 << "ms" << std::endl;

	// Compare the device results with software results
	match &= verify_fe_to_mont(buffer_oF2M);




	///////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
	//benchmarking mont_to_fe
	a.clear();
	init_data_mont_to_fe(a);
	std::cout << "Benchmarking MONT_TO_FE with " << TEST_RUNS << " elements" << std::endl;

	// Allocate Buffer in Global Memory
	// Buffers are allocated using CL_MEM_USE_HOST_PTR for efficient memory and
	// Device-to-host communication

	cl::Buffer buffer_iM2F(context,
						   CL_MEM_ALLOC_HOST_PTR, // CL_MEM_WRITE_ONLY,
						   sizeof(ap_uint<384>) * TEST_RUNS, NULL);

	cl::Buffer buffer_oM2F(context,
						   CL_MEM_ALLOC_HOST_PTR, // CL_MEM_WRITE_ONLY,
						   sizeof(ap_uint<384>) * TEST_RUNS, NULL);

	mont_to_fe.setArg(0, TEST_RUNS);
	mont_to_fe.setArg(1, buffer_iM2F);
	mont_to_fe.setArg(2, buffer_oM2F);
	
	ap_uint<384>* m2f_input = (ap_uint<384>*)q.enqueueMapBuffer(buffer_iM2F, CL_TRUE, CL_MAP_WRITE, 0, sizeof(ap_uint<384>) * TEST_RUNS, NULL, NULL, &err);
	ap_uint<384>* m2f_output = (ap_uint<384>*)q.enqueueMapBuffer(buffer_oM2F, CL_TRUE, CL_MAP_READ, 0, sizeof(ap_uint<384>) * TEST_RUNS, NULL, NULL);
	
	std::copy(a.begin(), a.end(), m2f_input);
	
	std::cout << "kernel start------" << std::endl;
	std::cout << "Copying data..." << std::endl;
	gettimeofday(&start_time, 0);
	q.enqueueMigrateMemObjects({buffer_iM2F}, 0 /* 0 means from host*/);
	q.finish();

	std::cout << "Launching Kernel..." << std::endl;
	q.enqueueTask(mont_to_fe);
	q.finish();

	std::cout << "Getting Results..." << std::endl;
	q.enqueueMigrateMemObjects({buffer_oM2F}, CL_MIGRATE_MEM_OBJECT_HOST);
	q.finish();

	gettimeofday(&end_time, 0);
	std::cout << "kernel end------" << std::endl;

	std::cout << "Execution time " << tvdiff(&start_time, &end_time) / 1000.0 << "ms" << std::endl;

	// Compare the device results with software results
	match &= verify_mont_to_fe(buffer_oM2F);




	///////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
	//benchmarking mont_mult
	a.clear();
	std::vector<ap_uint<384>> b;
	init_data_mont_mult(a, b);
	std::cout << "Benchmarking MONT_MULT with " << TEST_RUNS << " elements" << std::endl;

	// Allocate Buffer in Global Memory
	// Buffers are allocated using CL_MEM_USE_HOST_PTR for efficient memory and
	// Device-to-host communication

	cl::Buffer buffer_iMM(context,
						   CL_MEM_ALLOC_HOST_PTR, // CL_MEM_WRITE_ONLY,
						   sizeof(ap_uint<384>) * TEST_RUNS, NULL);

	cl::Buffer buffer_oMM(context,
						   CL_MEM_ALLOC_HOST_PTR, // CL_MEM_WRITE_ONLY,
						   sizeof(ap_uint<384>) * TEST_RUNS, NULL);

	mont_mult.setArg(0, TEST_RUNS);
	mont_mult.setArg(1, buffer_iMMa);
	mont_mult.setArg(2, buffer_iMMb);
	mont_mult.setArg(3, buffer_oMM);
	
	ap_uint<384>* mma_input = (ap_uint<384>*)q.enqueueMapBuffer(buffer_iMMa, CL_TRUE, CL_MAP_WRITE, 0, sizeof(ap_uint<384>) * TEST_RUNS, NULL, NULL, &err);
	ap_uint<384>* mmb_input = (ap_uint<384>*)q.enqueueMapBuffer(buffer_iMMa, CL_TRUE, CL_MAP_WRITE, 0, sizeof(ap_uint<384>) * TEST_RUNS, NULL, NULL, &err);
	ap_uint<384>* mmo_output = (ap_uint<384>*)q.enqueueMapBuffer(buffer_oMM, CL_TRUE, CL_MAP_READ, 0, sizeof(ap_uint<384>) * TEST_RUNS, NULL, NULL);
	
	std::copy(a.begin(), a.end(), mma_input);
	std::copy(b.begin(), b.end(), mmb_input);
	
	std::cout << "kernel start------" << std::endl;
	std::cout << "Copying data..." << std::endl;
	gettimeofday(&start_time, 0);
	q.enqueueMigrateMemObjects({buffer_iMMa, buffer_iMMb}, 0 /* 0 means from host*/);
	q.finish();

	std::cout << "Launching Kernel..." << std::endl;
	q.enqueueTask(mont_mult);
	q.finish();

	std::cout << "Getting Results..." << std::endl;
	q.enqueueMigrateMemObjects({buffer_oMM}, CL_MIGRATE_MEM_OBJECT_HOST);
	q.finish();

	gettimeofday(&end_time, 0);
	std::cout << "kernel end------" << std::endl;

	std::cout << "Execution time " << tvdiff(&start_time, &end_time) / 1000.0 << "ms" << std::endl;

	// Compare the device results with software results
	match &= verify_mont_mult(buffer_oMM);




	/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
	//FPGA and memory clean-up
	std::cout << "FPGA Clean-up..." << std::endl;
	cl::clReleaseCommandQueue(q);
	cl::clReleaseContext(context);
	cl::clReleaseDevice(device); 
	cl::clReleaseKernel(fe_to_mont);
	cl::clReleaseKernel(mont_to_fe);
	cl::clReleaseKernel(mont_mult);
	cl::clReleaseProgram(program);
	a.clear();
	b.clear();
	free(f2m_input);
	free(f2m_output);
	free(m2f_input);
	free(m2f_output);
	free(mma_input);
	free(mmb_input);
	free(mmo_output);


	return (match ? EXIT_SUCCESS : EXIT_FAILURE);
}

int main(int argc, const char *argv[])
{
	if (argc != 2)
	{
		std::cout << "Usage: " << argv[0] << " <XCLBIN File>" << std::endl;
		return EXIT_FAILURE;
	}
	benchmark(argv[1]);
	return 0;
}
