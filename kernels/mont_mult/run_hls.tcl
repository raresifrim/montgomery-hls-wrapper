#
# Copyright 1986-2022 Xilinx, Inc. All Rights Reserved.
# Copyright 2022-2023 Advanced Micro Devices, Inc. All Rights Reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Create a project
open_project -reset mont_mult

# Add design files
add_files mont_mult.cpp
# When compiling for Verilog RTL model comment following line
add_files rtl_model.cpp

# Add test bench & files
add_files -tb mont_mult_test.cpp
# JSON file
# uncomment if verilog rtl model is desired
# otherwise HLS model will be used
#add_files -blackbox rtl_model.json

# Set the top-level function
set_top mont_mult

# ########################################################
# Create a solution
open_solution -reset solution1 -flow_target vitis

# Define technology and clock rate

#ALVEO U55C PART
set_part {xcu55c-fsvh2892-2L-e}
#VARIUM C1100 (U55N) PART
#set_part {XCU55N-FSVH2892-2L-E}
#ALVEO U250
#set_part {xcu250-figd2104-2L-e}

create_clock -period "650MHz"

# Set variable to select which steps to execute
set hls_exec 3


csim_design

# Set any optimization directives
# End of directives

if {$hls_exec == 1} {
	# Run Synthesis and Exit
	csynth_design
} elseif {$hls_exec == 2} {
	# Run Synthesis, RTL Simulation and Exit
	csynth_design	
	cosim_design -tool xsim -trace_level all -wave_debug
} elseif {$hls_exec == 3} { 
	# Run Synthesis and RTL implementation with design export and Exit
	csynth_design	
	config_export -vivado_impl_strategy Performance_ExtraTimingOpt
    config_export -vivado_synth_strategy Flow_PerfOptimized_high
	config_export -vivado_phys_opt all
#	export_design -format xo -output mont_mult.xo
	export_design -flow impl -format xo -output mont_mult.xo 

} else {
	# Default is to exit after setup
	csynth_design
}

exit
