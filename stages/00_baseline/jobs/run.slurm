#!/bin/bash -l
#SBATCH --partition=poti
#SBATCH --nodelist=poti5
#SBATCH --time=23:00:00
#SBATCH --output=%j.out
#SBATCH --error=%j.err
#SBATCH --job-name=dla-00-baseline
#SBATCH --gres=gpu:1

set -euo pipefail

REPO_ROOT="$(cd "$SLURM_SUBMIT_DIR/../.." && pwd)"
WORK_DIR="$SCRATCH/dla_${SLURM_JOB_NAME}_${SLURM_JOB_ID}"
LOCAL_RESULTS_DIR="$WORK_DIR/results"
FINAL_RESULTS_DIR="$SLURM_SUBMIT_DIR/data/${SLURM_JOB_NAME}_${SLURM_JOB_ID}"

rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR" "$LOCAL_RESULTS_DIR" "$FINAL_RESULTS_DIR"

copyback() {
    echo "$LOCAL_RESULTS_DIR -> $FINAL_RESULTS_DIR"
    if [ -d "$LOCAL_RESULTS_DIR" ]; then
        cp -r "$LOCAL_RESULTS_DIR/." "$FINAL_RESULTS_DIR/" || true
    fi
}
trap copyback EXIT

cp "$REPO_ROOT/flake.nix"      "$WORK_DIR/"
cp "$REPO_ROOT/flake.lock"     "$WORK_DIR/"
cp "$SLURM_SUBMIT_DIR/dla.cu"  "$WORK_DIR/"
cp "$SLURM_SUBMIT_DIR/doe.csv" "$WORK_DIR/"

cd "$WORK_DIR"

RESULTS_FILE="$LOCAL_RESULTS_DIR/results.csv"
echo "run_id,repetition,num_particles,dim,spawn_dist,path_length,aggreg_prob,threads_per_block,time_seconds,frozen_particles,total_points" \
    > "$RESULTS_FILE"
cp "doe.csv" "$LOCAL_RESULTS_DIR/doe.csv"

export RESULTS_FILE LOCAL_RESULTS_DIR

nixw nix develop . --command bash -c '
set -euo pipefail

nvcc -O3 -lcurand -o dla dla.cu

echo "Concluído o DOE. Resultados em $RESULTS_FILE"

P_NUM=70000
P_DIM=700
P_SPAWN=90
P_PATH=80000
P_PROB=1.0
P_TPB=256

echo "=== NSIGHT COMPUTE (ncu) — confirma o diagnostico do kernel ==="
nixglhost -- ncu \
    --section SpeedOfLight \
    --section WarpStateStats \
    --section MemoryWorkloadAnalysis \
    --section Occupancy \
    --section ComputeWorkloadAnalysis \
    --section LaunchStats \
    --section SchedulerStats \
    -k "regex:randomWalk" \
    -c 1 -s 0 \
    -f -o "$LOCAL_RESULTS_DIR/ncu_randomWalk" \
    ./dla "$P_NUM" "$P_DIM" "$P_SPAWN" "$P_PATH" "$P_PROB" "$P_TPB" \
  && ncu --import "$LOCAL_RESULTS_DIR/ncu_randomWalk.ncu-rep" --page details \
         > "$LOCAL_RESULTS_DIR/ncu_randomWalk_details.txt" \
  || echo "AVISO: ncu falhou (provavel ERR_NVGPUCTRPERM ou sem perf counters). DOE preservado."

echo "Concluído. DOE + ncu em $LOCAL_RESULTS_DIR"
'
