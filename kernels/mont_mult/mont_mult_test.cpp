#include "mont_mult.h"

void init_data(std::vector<ap_uint<384>> &a,
			   std::vector<ap_uint<384>> &b){

 	a.push_back(ap_uint<384>("0x14962FD97EC63D4CED9C4058C31782F21E3C01D65692F22D235664D97AAAA38325161FD16F864FCB6CCD29E427AF6005"));
	b.push_back(ap_uint<384>("0x11988fe592cae3aa9a793e85b519952d67eb88a9939d83c08de5476c4c95b6d50a76e6a609d104f1f4df1f341c341746"));
	a.push_back(ap_uint<384>("0x40C0FEEEDAE57E52C0DE2E774A0A2C9B9A9E30E75961CBFBBE9B5EE4D660858B67A1CD99521A90228E9FDDA5BE210A3"));
	b.push_back(ap_uint<384>("0x11988fe592cae3aa9a793e85b519952d67eb88a9939d83c08de5476c4c95b6d50a76e6a609d104f1f4df1f341c341746"));	
}

void verify(std::vector<ap_uint<384>>result){

	std::vector<ap_uint<384>> result_gold;
	
	result_gold.push_back(ap_uint<384>("0x0D447CE29CB5923C505ED1427730BB5D8A7535B98BD3E9154BF819B573331B78B93D68FF2E725C9339C13E272FAAD997"));
	result_gold.push_back(ap_uint<384>("0x04C7C800D03360746099061DD7A74C399DAB66943A8AC7A7EEF8172C7C4CDF789970CE8B46B03AF1927F49D9B9C23855"));
	
	if(result_gold == result){
		cout << endl << "TEST PASSED!" << endl << endl;
	} else {
		cout << endl << "TEST FAILED!" << endl << endl;
	}

}

int main(){

	std::vector<ap_uint<384>> a;
	std::vector<ap_uint<384>> b;
	std::vector<ap_uint<384>> result_expected;
	init_data(a, b);
	
	ap_uint<384> results[a.size()];
	mont_mult(a.size(), &a[0], &b[0], results);
	
	for(int i=0; i<a.size(); i++){
		result_expected.push_back(results[i]);
	}
	
	verify(result_expected);
}
