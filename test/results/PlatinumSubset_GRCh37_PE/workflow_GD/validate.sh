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

# compare GATK Variants files.
module load ngs-utils

"${EBROOTNGSMINUTILS}/bin/vcf-compare_2.0.sh" \
-1 "${TRUTHDIR}/variants/${test_name}.variant.calls.genotyped.vcf.gz" \
-2 "${RESULTSDIR}/variants/${PROJECT}.variant.calls.genotyped.vcf.gz" -o "${OUTDIR}" \
| printf '%s\t%s\t%s\n' "vcf-compare variants:" "FAIL" "vcf missing" >> "${OUTDIR}/tracker"

if grep -q 'TP rate: 100.00%' "${OUTDIR}/vcfStats.txt"
then
	printf '%s\t%s\t%s\n' "vcf-compare variants:" "PASS" "" >> "${OUTDIR}/tracker"
else 
	printf '%s\t%s\t%s\n' "vcf-compare variants:" "FAIL" "TP<100%" >> "${OUTDIR}/tracker"
	cat ${OUTDIR}/vcfStats.txt >> "${OUTDIR}/validate.out"
	failed=1
fi

exit "${failed}"