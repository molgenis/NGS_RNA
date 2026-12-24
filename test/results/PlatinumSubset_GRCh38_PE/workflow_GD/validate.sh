#!/usr/bin/bash
set -euo pipefail

RESULTSDIR="${1}"
TRUTHDIR="${2}"
OUTDIR="${3}"
PROJECT="${4}"
failed=0

test_name=$(basename ${OUTDIR})

# compare STAR Splice Junctions files.
if diff "${TRUTHDIR}/star_sj/" "${RESULTSDIR}/star_sj/"
then
	printf '%s\t%s\t%s\n' "STAR Splice junctions:" "PASS" "" >> "${OUTDIR}/tracker"
else
	printf '%s\t%s\t%s\n' "STAR Splice junctions:" "FAIL" "Files differ" >> "${OUTDIR}/tracker"

	failed=1
fi

# compare STAR ReadsPerGene files.
## placeholder diff "${TRUTHDIR}/star_ReadsPerGene/" "${RESULTSDIR}/star_ReadsPerGene/"

# Pipeline finished notify log check
TMPROOT="${OUTDIR%%/tmp/NGS_RNA/*}"

if [[ -e "${TMPROOT}/logs/${test_name}/run01.pipeline.finished" ]]
then
	printf '%s\t%s\t%s\n' "Pipeline finished notify log:" "PASS" "" >> "${OUTDIR}/tracker"
else
	printf '%s\t%s\t%s\n' "Pipeline finished notify log:" "FAIL" "run01.pipeline.finished missing" >> "${OUTDIR}/tracker"
	failed=1
fi

exit "${failed}"
