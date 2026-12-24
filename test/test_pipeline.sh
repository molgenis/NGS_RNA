#!/usr/bin/env bash
#SBATCH --time=05:59:00
#SBATCH --cpus-per-task 1
#SBATCH --mem 1gb
#SBATCH --open-mode=append
#SBATCH --export=NONE
#SBATCH --get-user-env

set -euo pipefail

# ========================
# DEFAULTS
# ========================
SAMPLESHEET=""
WORKFLOW=""
OUTDIR=""
LOG_PREFIX="[TEST_PIPELINE]"
ERROR_PREFIX="[ERROR]"
GROUP='umcg-atd'

host=$(hostname -s)

if [[ "${host}" == lt-* || "${host}" == lifter ]]
then
	TMP="tmp08"
	headnode=lifter
elif [[ "${host}" == hc-* || "${host}" == hyperchicken ]]
then
	TMP="tmp09"
	headnode=hyperchicken
else
	echo "No valid host(${host}) to run Jenkins."
fi


# ========================
# FUNCTIONS
# ========================
print_help() {
cat <<EOF
Usage:
	test_pipeline.sh --samplesheet <file> --workflow <file> --outdir <dir>

Required arguments:
	-s, --samplesheet	Path to samplesheet CSV
	-w, --workflow		Path to workflow CSV
	-o, --outdir		Output directory

Optional:
	-h, --help		Show this help

Example:
		test_pipeline.sh \\
		--samplesheet samplesheets/sr_hg38.csv \\
		--workflow workflows/workflow_STAR.csv \\
		--outdir runs/sr_hg38__STAR
EOF
}

log() {
	echo -e "$(date '+%F %T') ${LOG_PREFIX} $*"
}
die() {
	echo -e "$(date '+%F %T') ${ERROR_PREFIX} $*"
}

# ========================
# ARG PARSING
# ========================
if [[ $# -eq 0 ]]; then
	print_help
	exit 1
fi

while [[ $# -gt 0 ]]; do
	case "${1}" in
		-s|--samplesheet)
			SAMPLESHEET="${2:-}"
			shift 2
			;;
		-f|--workflow)
			WORKFLOW="${2:-}"
			shift 2
			;;
		-p|--pipeline)
			PIPELINE="${2:-}"
			shift 2
			;;
		-w|--workdir)
			WORKDIR="${2:-}"
			shift 2
			;;
		-h|--help)
			print_help
			exit 0
			;;
		*)
			exit 1
			;;
	esac
done


# ========================
# CHECK PARAMS
# ========================
[[ -z "${SAMPLESHEET}" ]] && die "Missing --samplesheet"
[[ -z "${WORKFLOW}" ]] && die "Missing --workflow"
[[ -z "${WORKDIR}" ]] && die "Missing --workdir"
[[ -z "${PIPELINE}" ]] && die "Missing --pipeline"
[[ -f "${PIPELINE}" ]] || die "Pipeline not found: ${PIPELINE}"
[[ -f "${WORKFLOW}" ]] || die "Workflow not found: ${WORKFLOW}"

log "Starting pipeline"
log "Samplesheet : ${SAMPLESHEET}"
log "Workflow		: ${WORKFLOW}"
log "workDir		 : ${WORKDIR}"
log "pipeline		: ${PIPELINE}"
log "SLURM job	 : ${SLURM_JOB_ID:-local}"

START_TIME=$(date +%s)


# ========================
# Monitor pipeline status
# ========================
function checkIfFinished(){
	local _projectName="${1}"
	count=0
	minutes=0
	while [ ! -e "/groups/${GROUP}/${TMP}/projects/NGS_RNA/${_projectName}/run01/jobs/pipeline.finished" ]
	do

		if [ -e "/groups/${GROUP}/${TMP}/logs/${_projectName}/run01.pipeline.failed" ]
		then
			log "${_projectName} status is failed."
			exit 1
		fi

		log "${_projectName} is not finished in ${minutes} minutes, sleeping for 1 minutes"
		sleep 60
		minutes=$((minutes+1))

		count=$((count+1))
		if [[ "${count}" -ge 80 ]]
		then
			log "the test was not finished within 80 minutes, let's kill it"
				for i in "/groups/${GROUP}/${TMP}/projects/NGS_RNA/${_projectName}/run01/jobs/s"*".sh"
			do
				if [[ ! -f "${i}.finished" ]]
				then
					log "$(basename $i) is not finished"
				fi
			done
			exit 1
		fi
	done
	log "${_projectName} test ended."
}

# ========================
# PREPARE AND RUN PIPELINE
# ========================

_projectName=$(basename "${WORKDIR}")
_sheetName=$(basename "${SAMPLESHEET%.csv}")
_generatedScriptsFolder="${WORKDIR}/generatedscripts"

#cleanup
rm -rfv "/groups/${GROUP}/${TMP}/projects/NGS_RNA/${_projectName}"
rm -rfv "/groups/${GROUP}/${TMP}/tmp/NGS_RNA/${_projectName}"
rm -rfv "/groups/${GROUP}/${TMP}/tmp/NGS_RNA/betaAutotest/runs/${_projectName}"
mkdir -p -m 2770 "${WORKDIR}"/generatedscripts
#mkdir -p	"${WORKDIR}/rawdata/ngs/MY_TEST_BAM_PROJECT"
mkdir -p -m 2770 "/groups/${GROUP}/${TMP}/rawdata/ngs/MY_TEST_BAM_PROJECT"

rsync -r --verbose --recursive --links --no-perms --times --group --no-owner --devices --specials "${PIPELINE}/test/rawdata/MY_TEST_BAM_PROJECT/"SRR1552906[249]_[12].fq.gz "/groups/${GROUP}/${TMP}/rawdata/ngs/MY_TEST_BAM_PROJECT/"

log "copy generate template"
cp "${PIPELINE}/templates/generate_template.sh" "${_generatedScriptsFolder}/generate_template.sh"


module load NGS_RNA/betaAutotest
module list

#fix template and samplesheet for test
cp "${PIPELINE}/test/samplesheets/${SAMPLESHEET}" "${_generatedScriptsFolder}"
perl -pi -e "s|/groups/umcg-atd/tmp01/|/groups/umcg-atd/${TMP}/|g" "${_generatedScriptsFolder}/${SAMPLESHEET}"
perl -p -e "s|${_sheetName}|${_projectName}|g" "${_generatedScriptsFolder}/${SAMPLESHEET}" > "${_generatedScriptsFolder}/${SAMPLESHEET}.tmp"
mv -v "${_generatedScriptsFolder}/${SAMPLESHEET}"{.tmp,}
cd "${_generatedScriptsFolder}/"
perl -pi -e "s|parameters.\\\$\\{host\\}|parameters.${headnode}|g" generate_template.sh
workflowType=$(basename "${WORKFLOW}" .csv)   # workflow_GD
workflowType="${workflowType#workflow_}"      # GD

bash generate_template.sh -c "${EBROOTNGS_RNA}/create_external_samples_ngs_projects_workflow.csv" -g umcg-atd -p "${SAMPLESHEET%.csv}" -w "${_generatedScriptsFolder}" -f "${SAMPLESHEET%.csv}" -t "${TMP}" -o "${workflowType}"

cd scripts

bash CreateExternSamplesProjects_0.sh

cd "/groups/${GROUP}/${TMP}/projects/NGS_RNA/${_projectName}/run01/jobs/"

# reduce runtime
perl -pi -e 's|mem 40gb|mem 10gb|' *.sh
perl -pi -e 's|mem 60gb|mem 40gb|' *.sh
perl -pi -e 's|mem 20gb|mem 10gb|' *.sh
perl -pi -e 's|Xmx18g|Xmx9g|' s*_GatkHaplotypeCallerGvcf_*.sh
perl -pi -e 's|-ERC GVCF|-L 1 -L 15 -L 16 -L 2 -L 22 -L 3 -L 4 -L 5 -L 6 -L 8 \\\n  -ERC GVCF|' s*_GatkHaplotypeCallerGvcf_*.sh
perl -pi -e 's|--time=16:00:00|--time=05:59:00|' *.sh
perl -pi -e 's|--time=23:00:00|--time=05:59:00|' *.sh
perl -pi -e 's|--time=23:59:00|--time=05:59:00|' *.sh
perl -pi -e 's|cpus-per-task 8|cpus-per-task 4|' *.sh
perl -pi -e 's|runThreadN 8|runThreadN 4|' s*_STAR_*.sh
perl -pi -e 's|limitBAMsortRAM 45000000000|limitBAMsortRAM 40000000000|' s*_STAR_*.sh

# temporary time reducer
perl -pi -e 's|--sjdbGTFfile|\\ #--sjdbGTFfile|' s*_STAR_*.sh

sh submit.sh

# wait until pipeline is finished with a max op 35 min runtime.
checkIfFinished "${_projectName}"

exit 0
