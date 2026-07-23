#!/bin/bash -l
#SBATCH --partition=poti
#SBATCH --nodelist=poti5
#SBATCH --time=23:00:00
#SBATCH --output=%j.out
#SBATCH --error=%j.err
#SBATCH --job-name=dla-04-blk-sweep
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

BLK_VALUES="4 8 16 32"

RESULTS_ALL="$LOCAL_RESULTS_DIR/results_all.csv"
echo "blk,run_id,repetition,num_particles,dim,spawn_dist,path_length,aggreg_prob,threads_per_block,time_seconds,frozen_particles,total_points" \
    > "$RESULTS_ALL"
cp "doe.csv" "$LOCAL_RESULTS_DIR/doe.csv"

export BLK_VALUES RESULTS_ALL LOCAL_RESULTS_DIR

nixw nix develop . --command bash -c '
set -euo pipefail

P_NUM=70000; P_DIM=700; P_SPAWN=90; P_PATH=80000; P_PROB=1.0; P_TPB=256

for BLK in $BLK_VALUES; do
    echo "################ BLK=$BLK ################"
    BIN="dla_blk${BLK}"
    nvcc -O3 -DBLK=$BLK -lcurand -o "$BIN" dla.cu

    RESULTS_FILE="$LOCAL_RESULTS_DIR/results_blk${BLK}.csv"
    echo "run_id,repetition,num_particles,dim,spawn_dist,path_length,aggreg_prob,threads_per_block,time_seconds,frozen_particles,total_points" \
        > "$RESULTS_FILE"

    tail -n +2 doe.csv | while IFS=, read -r run_id num_particles dim spawn_dist path_length aggreg_prob threads_per_block repetitions; do
        for rep in $(seq 1 "$repetitions"); do
            echo "BLK=$BLK run_id=$run_id rep=$rep (particles=$num_particles dim=$dim tpb=$threads_per_block)"
            output=$(nixglhost -- ./"$BIN" "$num_particles" "$dim" "$spawn_dist" "$path_length" "$aggreg_prob" "$threads_per_block" 2>&1) || {
                echo "ERRO: BLK=$BLK run_id=$run_id rep=$rep falhou" >&2
                echo "$run_id,$rep,$num_particles,$dim,$spawn_dist,$path_length,$aggreg_prob,$threads_per_block,NA,NA,NA" >> "$RESULTS_FILE"
                echo "$BLK,$run_id,$rep,$num_particles,$dim,$spawn_dist,$path_length,$aggreg_prob,$threads_per_block,NA,NA,NA" >> "$RESULTS_ALL"
                continue
            }
            time_sec=$(echo "$output" | grep "Tempo de execução"    | grep -oE "[0-9]+(\.[0-9]+)?" | head -1 || true)
            frozen=$(echo  "$output" | grep "Partículas congeladas" | grep -oE "[0-9]+"            | head -1 || true)
            total=$(echo   "$output" | grep "Total de pontos"       | grep -oE "[0-9]+"            | head -1 || true)
            : "${time_sec:=NA}" "${frozen:=NA}" "${total:=NA}"
            echo "$run_id,$rep,$num_particles,$dim,$spawn_dist,$path_length,$aggreg_prob,$threads_per_block,$time_sec,$frozen,$total" >> "$RESULTS_FILE"
            echo "$BLK,$run_id,$rep,$num_particles,$dim,$spawn_dist,$path_length,$aggreg_prob,$threads_per_block,$time_sec,$frozen,$total" >> "$RESULTS_ALL"
            echo "  -> ${time_sec}s | frozen=$frozen | total=$total"
        done
    done

    GPU="${CUDA_VISIBLE_DEVICES%%,*}"; GPU="${GPU:-0}"
    INTERVAL=0.1
    ESAMPLES="$LOCAL_RESULTS_DIR/energy_samples_blk${BLK}.csv"
    ESUMMARY="$LOCAL_RESULTS_DIR/energy_summary_blk${BLK}.csv"
    echo "epoch_s,power_w" > "$ESAMPLES"
    (
        while true; do
            ts=$(date +%s.%N)
            p=$(nvidia-smi --query-gpu=power.draw --format=csv,noheader,nounits -i "$GPU" 2>/dev/null | tr -d " ")
            if [ -n "$p" ]; then echo "$ts,$p" >> "$ESAMPLES"; fi
            sleep "$INTERVAL"
        done
    ) &
    SAMPLER_PID=$!
    T0=$(date +%s.%N)
    eoutput=$(nixglhost -- ./"$BIN" "$P_NUM" "$P_DIM" "$P_SPAWN" "$P_PATH" "$P_PROB" "$P_TPB")
    T1=$(date +%s.%N)
    kill "$SAMPLER_PID" 2>/dev/null || true
    ptime=$(echo "$eoutput" | grep "Tempo de execução" | grep -oE "[0-9]+(\.[0-9]+)?" | head -1 || true)
    ptime="${ptime:-NA}"
    awk -F, -v t0="$T0" -v t1="$T1" -v progt="$ptime" -v np="$P_NUM" -v gpu="$GPU" -v blk="$BLK" '"'"'
        BEGIN { c=0 }
        NR>1 { t[c]=$1; p[c]=$2; psum+=$2; if ($2>pmax) pmax=$2; c++ }
        END {
            energy=0
            for (i=1; i<c; i++) energy += (t[i]-t[i-1]) * (p[i]+p[i-1]) / 2.0
            pmean=(c>0)?psum/c:0
            print  "blk,num_particles,gpu,prog_time_s,window_s,samples,energy_j,power_mean_w,power_max_w"
            printf "%s,%s,%s,%s,%.3f,%d,%.2f,%.2f,%.2f\n", blk, np, gpu, progt, t1-t0, c, energy, pmean, pmax
        }
    '"'"' "$ESAMPLES" | tee "$ESUMMARY"

    nixglhost -- ncu \
        --section SpeedOfLight \
        --section WarpStateStats \
        --section MemoryWorkloadAnalysis \
        --section Occupancy \
        --section ComputeWorkloadAnalysis \
        -k "regex:randomWalk" \
        -c 1 -s 0 \
        -f -o "$LOCAL_RESULTS_DIR/ncu_randomWalk_blk${BLK}" \
        ./"$BIN" "$P_NUM" "$P_DIM" "$P_SPAWN" "$P_PATH" "$P_PROB" "$P_TPB" \
      && ncu --import "$LOCAL_RESULTS_DIR/ncu_randomWalk_blk${BLK}.ncu-rep" --page details \
             > "$LOCAL_RESULTS_DIR/ncu_randomWalk_blk${BLK}_details.txt" \
      || echo "AVISO: ncu falhou para BLK=$BLK (ERR_NVGPUCTRPERM?). DOE/energia preservados."
done

echo "Concluído. Varredura de BLK em $LOCAL_RESULTS_DIR"
'
