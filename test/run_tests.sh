#!/usr/bin/env bash
set -euo pipefail

# ------------------------
# DEFAULTS
# ------------------------
declare -a workflows=("workflow_STAR.csv" "workflow_GD.csv")
declare -A JOBID_TO_TEST
constraint=''

host=$(hostname -s)

if [[ "${host}" == "lifter" ]]
then
	tmpdirectory="tmp08" # "${2}"
	prm="prm08"
elif [[ "${host}" == "hyperchicken" ]]
then
	tmpdirectory="tmp09" # "${2}"
	prm="prm09"
	constraint="--constraint=${prm}"
else
	echo "No valid host to run Jenkins."
	exit 1
fi

groupName="umcg-atd" # "${3}"
workDir="/groups/${groupName}/${tmpdirectory}/tmp/NGS_RNA/betaAutotest"
logsDir="/groups/${groupName}/${tmpdirectory}/logs/"
pipelineDir="${workDir}/NGS_RNA"
projectsDir="/groups/${groupName}/${tmpdirectory}/projects/NGS_RNA/"
TruthSetDir="${pipelineDir}/test/results"
runDir="${workDir}/runs"
NGS_RNA_VERSION="NGS_DNA/betaAutotest"
CONFIG="${pipelineDir}/test/config.tsv"
LAST_LINES=0

FILTER_TESTS=""
FILTER_SAMPLE=""
FILTER_WORKFLOW=""

# ------------------------
# HELP FUNCTION
# ------------------------
function print_help() {
cat <<EOF

NGS_RNA test wrapper

Usage:
	./run_tests.sh [options]

Options:
	-t, --tests			Comma-separated list of tests
						example: PlatinumSubset_pe_hg38_workflow_STAR

	-s, --samplesheet		Filter by samplesheet name
								example: PlatinumSubset_GRCh37_PE
	-w, --workflow			Filter by workflow
								example: workflow_STAR, workflow_GD
	-p, --pullrequestid NR
	-h, --help				Show this help message

Examples:
	# Run all tests
	./run_tests.sh -p NR

	# Run only STAR workflow
	./run_tests.sh -p NR -w workflow_STAR or workflow_GD

	# Run specific tests
	./run_tests.sh -t	( PlatinumSubset_GRCh37_PE, PlatinumSubset_GRCh38_PE, PlatinumSubset_GRCh37_SR PlatinumSubset_GRCh38_SR )

Notes:
	- Tests are automatically generated as:
			<sampleheet>_<workflow>

	- Output is written to:
			runs/<test_name>/

	- SLURM logs are stored per test in:
			runs/<test_name>/*.out and *.err

EOF
}

# ------------------------
# ARGUMENT PARSING
# ------------------------
while [[ $# -gt 0 ]]; do
	case "${1}" in
		-t|--tests)
			FILTER_TESTS="${2}"
			shift 2
			;;
		-s|--sample)
			FILTER_SAMPLE="${2}"
			shift 2
			;;
		-w|--workflow)
			FILTER_WORKFLOW="${2}"
			shift 2
			;;
		-p|--pullrequestid)
			PULLREQUEST="${2}"
			shift 2
			;;
		-h|--help)
			print_help
			exit 0
			;;
		*)
			echo "Unknown argument: ${1}"
			exit 1
			;;
	esac
done

if [[ -z "${PULLREQUEST:-}" ]]
then
	echo "Error: -p/--pullrequestid is required." >&2
	print_help
	exit 1
fi


# split comma-separated lists
IFS=',' read -r -a TEST_LIST <<< "${FILTER_TESTS}"
IFS=',' read -r -a SAMPLE_LIST <<< "${FILTER_SAMPLE}"
IFS=',' read -r -a WORKFLOW_LIST <<< "${FILTER_WORKFLOW}"


# ------------------------
# FUNCTIONS
# ------------------------
function contains() {
	local value="${1}"
	shift
	for item in "${@}"; do
		[[ "${item}" == "${value}" ]] && return 0
	done
	return 1
}

#get fileList for results dir, exclude fastqs and bams.
function list_files() {
	(cd "${1}" && find . \( -name alignment -o -name fastqs -o -name fastqc \) -prune -o ! -type d -print | sort)
}

function get_slurm_state() {
	local jobid="${1}"
	local state=""

	state=$(sacct -j "${jobid}" --format=State -n 2>/dev/null \
		| head -n 1 \
		| xargs \
		| cut -d' ' -f1 || true)

	echo "${state:-UNKNOWN}"
}

function should_run_test() {
	local sample="${1}"
	local workflow="${2}"
	local test_name="${sample}_${workflow}"

	# filter down on specific test
	if [[ -n "${FILTER_TESTS}" ]]; then
		contains "${test_name}" "${TEST_LIST[@]}" || return 1
	fi

	# filter on sample
	if [[ -n "${FILTER_SAMPLE}" ]]; then
		contains "${sample}" "${SAMPLE_LIST[@]}" || return 1
	fi

	# filter on workflow
	if [[ -n "${FILTER_WORKFLOW}" ]]; then
		contains "${workflow}" "${WORKFLOW_LIST[@]}" || return 1
	fi
	return 0
}

function prepareEnv() {
	#cleanup
	rm -rf "${workDir:?empty}"*
	mkdir -p -m 2770 "${pipelineDir}"
	mkdir -p -m 2770 "${runDir}"

	# EXTRA STEP TO GET THE DATA ON THE MACHINE
	cd "${workDir}"
	git clone https://github.com/molgenis/NGS_RNA.git

	# COPY DATA TO PIPELINEFOLDER
	cd "${pipelineDir}"

	##Fetch PULLREQUEST from repo and merge with clone
	git fetch --tags --progress https://github.com/molgenis/NGS_RNA/ +refs/pull/*:refs/remotes/origin/pr/*
	COMMIT=$(git rev-parse refs/remotes/origin/pr/"${PULLREQUEST}"/merge^{commit})
	echo "checkout commit: COMMIT"
	git checkout -f "${COMMIT}"
}

function prepareTestDir() {
	local test_name="${1:?empty}"
	#cleanup and create runDir
	rm -rf "${projectsDir:?empty}/${test_name}"
	rm -rf "${logsDir:?empty}/${test_name}"
	mkdir -p -m 2770 "${runDir}/${test_name}"
}

function job_running() {
	local jobid="${1}"
	squeue -j "${jobid}" -h | grep -q .
}

function print_status() {
	local lines=0
	local last="${LAST_LINES:-0}"

	[[ "$last" =~ ^[0-9]+$ ]] || last=0

	if [[ "${last}" -gt 0 ]]; then
		printf "\033[%dA" "$last"
	fi
	echo "=== TEST STATUS ==="
	printf "%-40s (%-10s)\n" \
			"test_name" "slurm_status"
	lines="${lines}"+1

	for jobid in "${!JOBID_TO_TEST[@]}"; do
		test_name="${JOBID_TO_TEST[$jobid]}"
		slurm_state="$(get_slurm_state "${jobid}" || echo UNKNOWN)"

		printf "%-40s %-10s\n" \
			"${test_name}:" "${slurm_state}"

		lines="${lines}"+1
	done

	LAST_LINES="${lines}"
}

# ------------------------
#	MAIN
# ------------------------
echo "=== PREPARE ENVIRONMENT ==="
prepareEnv

echo "=== SUBMITTING TESTS ==="
while read -r name sheet truth || [[ -n "$name" ]]; do
	[[ "${name}" =~ ^#.*$ || -z "${name}" ]] && continue

	for wf in "${workflows[@]}"; do
		wf_name=$(basename "${wf}" .csv)

		if ! should_run_test "${name}" "${wf_name}"; then
			continue
		fi

		test_name="${name}_${wf_name}"
		outdir="${runDir}/${test_name}"

		prepareTestDir "${test_name}"

		echo "Submitting ${test_name}"
		echo "sbatch ${constraint} --parsable \
		"${constraint}" \
		--job-name="${test_name}" \
		--output=${outdir}/%x-%j.out \
		--error=${outdir}/%x-%j.err \
		${pipelineDir}/test/test_pipeline.sh \
		--samplesheet ${sheet} \
		--workflow ${wf} \
		--workdir ${outdir} \
		--pipeline ${pipelineDir}"

		jobid=$(sbatch --parsable \
		"${constraint}" \
		--job-name="${test_name}" \
		--output="${outdir}/%x-%j.out" \
		--error="${outdir}/%x-%j.err" \
		${pipelineDir}/test/test_pipeline.sh \
		--samplesheet "${sheet}" \
		--workflow "${wf}" \
		--workdir "${outdir}" \
		--pipeline "${pipelineDir}")

		JOBID_TO_TEST["${jobid}"]="${test_name}"
	done
done < "${CONFIG}"

# ------------------------
# WAIT FOR JOBS
# ------------------------
echo "=== WAITING FOR JOBS ==="

while true; do
	running=0

	for jobid in "${!JOBID_TO_TEST[@]}"; do
		if job_running "${jobid}"; then
			running=1
		fi
	done

	print_status
	[[ "${running}" -eq 0 ]] && break
	sleep 20
done

# ------------------------
# COMPARE RESULTS
# ------------------------
echo "=== COMPARING RESULTS ==="

while read -r name sheet truth || [[ -n "$name" ]]; do
	[[ "${name}" =~ ^#.*$ || -z "${name}" ]] && continue

	for wf in "${workflows[@]}"; do
		wf_name=$(basename "${wf}" .csv)

		if ! should_run_test "${name}" "${wf_name}"; then
			continue
		fi

		test_name="${name}_${wf_name}"
		outdir="${runDir}/${test_name}"
		resultsDir="${projectsDir}/${test_name}/run01/results/"
		truthBaseDir="${pipelineDir}/test/results/${name}/${wf_name}"
		truthDir="${pipelineDir}/test/results/${name}/${wf_name}/truth"
		reasons=()
		tested+=("${test_name}")

		mkdir -p "${outdir}"
		echo "Comparing ${test_name}"

		#fetch filelist
		truthList=$(list_files "${truthDir}")
		resultslist=$(list_files "${resultsDir}")

		# General check if all files if thruthDir are also in outputDir.
		if [[ ! -d "${resultsDir}" ]]; then
			reasons+=("No results,")
		elif differ=$(diff <(echo "${truthList}") <(echo "${resultslist}")); then
			printf '%s\t%s\t%s\n' "OutputDir-compare:" "PASS" "" > "${outdir}/tracker"
		else
			printf '%s\t%s\t%s\n' "OutputDir-compare:" "FAIL" "Results directories are different" > "${outdir}/tracker"
			printf '%s\n' "${differ}" > "${outdir}/outputdir-compare.diff"
			reasons+=("OutputDir-compare,")
		fi

		# Diff README (with all pipeline version) remained the same.
		if  differ=$(diff -q "${truthDir}/README.txt" "${resultsDir}/README.txt"); then
			printf '%s\t%s\t%s\n' "README+toolVersions:" "PASS" "" >> "${outdir}/tracker"

		else
			printf '%s\t%s\t%s\n' "README+toolVersions:" "FAIL" "Changed" >> "${outdir}/tracker"
			printf '%s\n' "${differ}" > "${outdir}/README-compare.diff"
			reasons+=("READMEs differ,")
		fi

		#run specific validation scripts per test case.
		if bash "${truthBaseDir}/validate.sh" \
			"${resultsDir}" \
			"${truthDir}" \
			"${outdir}" \
			"${name}"

		then
			echo "validate.sh ${test_name} done"
		else
			reasons+=("validate.sh error")
		fi
		# safe the test outcome in 'status'
		if (( ${#reasons[@]} == 0 )); then
			echo "PASS" > "${outdir}/status"
		else
			echo "FAIL ${reasons[*]}" > "${outdir}/status"
		fi
	done
done < "${CONFIG}"

# ------------------------
# SUMMARY REPORT
# ------------------------
if [[ -t 1 ]]; then
	green=$'\e[32m'; red=$'\e[31m'; reset=$'\e[0m'
else
	green=""; red=""; reset=""
fi

pass=0
fail=0
line=$(printf '%.0s-' {1..100})

echo "TEST REPORT  $(date '+%Y-%m-%d %H:%M')"
echo "${line}"
printf '%-40s %-6s %s\n' "TEST" "STATUS" "REASON"
echo "${line}"

for test_name in "${tested[@]}"; do
	read -r status reason < "${runDir}/${test_name}/status"

	if [[ "${status}" == "PASS" ]]; then
		color="${green}"; pass=$((pass + 1))
	else
		color="${red}"; fail=$((fail + 1))
	fi

	printf '%-40s %s%-6s%s %s\n' "${test_name}" "${color}" "${status}" "${reset}" "${reason}"
	if [[ -f "${runDir}/${test_name}/tracker" ]]; then
	while IFS=$'\t' read -r subtest sub_status sub_reason || [[ -n "${subtest}" ]]; do
		[[ -z "${subtest}" ]] && continue
		if [[ "${sub_status}" == "PASS" ]]; then
			sub_color="${green}"; pass=$((pass + 1))
		else
			sub_color="${red}"; fail=$((fail + 1))
		fi
		printf ' - %-37s %s%-6s%s %s\n' "${subtest}" "${sub_color}" "${sub_status}" "${reset}" "${sub_reason}"
	done < "${runDir}/${test_name}/tracker"
fi
	echo
	echo "${line}"
done

echo "${line}"
echo "Total: $(( pass + fail ))   PASS: ${pass}   FAIL: ${fail}"

exit 0