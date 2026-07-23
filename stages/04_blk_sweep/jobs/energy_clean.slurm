#!/bin/bash -l
#SBATCH --partition=poti
#SBATCH --nodelist=poti5
#SBATCH --time=02:00:00
#SBATCH --output=%j.out
#SBATCH --error=%j.err
#SBATCH --job-name=dla-04-energy-clean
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

cp "$REPO_ROOT/flake.nix"     "$WORK_DIR/"
cp "$REPO_ROOT/flake.lock"    "$WORK_DIR/"
cp "$SLURM_SUBMIT_DIR/dla.cu" "$WORK_DIR/"

cd "$WORK_DIR"

BLK_VALUES="4 8 16 32"
REPS=5
COOLDOWN=15
INTERVAL=0.1
IDLE_N=20

P_NUM=70000; P_DIM=700; P_SPAWN=90; P_PATH=80000; P_PROB=1.0; P_TPB=256

export WORK_DIR LOCAL_RESULTS_DIR BLK_VALUES REPS COOLDOWN INTERVAL IDLE_N
export P_NUM P_DIM P_SPAWN P_PATH P_PROB P_TPB

nixw nix develop . --command bash -c '
set -euo pipefail

GPU="${CUDA_VISIBLE_DEVICES%%,*}"; GPU="${GPU:-0}"

for BLK in $BLK_VALUES; do
    echo "### compilando dla_blk${BLK} ###"
    nvcc -O3 -DBLK=$BLK -lcurand -o "dla_blk${BLK}" dla.cu
done

ECSV="$LOCAL_RESULTS_DIR/energy_clean.csv"
echo "blk,rep,prog_time_s,window_s,samples,idle_w,energy_j,net_energy_j,power_mean_w,power_max_w" > "$ECSV"

ALL_SAMPLES="$LOCAL_RESULTS_DIR/energy_clean_samples.csv"
echo "blk,rep,epoch_s,power_w" > "$ALL_SAMPLES"

for rep in $(seq 1 "$REPS"); do
    for BLK in $BLK_VALUES; do
        BIN="dla_blk${BLK}"
        echo "################ rep=$rep BLK=$BLK : cooldown ${COOLDOWN}s ################"
        sleep "$COOLDOWN"

        idle_sum=0; idle_n=0
        for i in $(seq 1 "$IDLE_N"); do
            p=$(nvidia-smi --query-gpu=power.draw --format=csv,noheader,nounits -i "$GPU" 2>/dev/null | tr -d " ")
            if [ -n "$p" ]; then
                idle_sum=$(awk -v a="$idle_sum" -v b="$p" '"'"'BEGIN{printf "%.4f", a+b}'"'"')
                idle_n=$((idle_n+1))
            fi
            sleep 0.1
        done
        idle_w=$(awk -v s="$idle_sum" -v n="$idle_n" '"'"'BEGIN{printf "%.2f", (n>0)?s/n:0}'"'"')
        echo "  idle baseline = ${idle_w} W (${idle_n} amostras)"

        RUNSAMP="$WORK_DIR/samp_blk${BLK}_rep${rep}.csv"
        echo "epoch_s,power_w" > "$RUNSAMP"
        (
            while true; do
                ts=$(date +%s.%N)
                p=$(nvidia-smi --query-gpu=power.draw --format=csv,noheader,nounits -i "$GPU" 2>/dev/null | tr -d " ")
                if [ -n "$p" ]; then echo "$ts,$p" >> "$RUNSAMP"; fi
                sleep "$INTERVAL"
            done
        ) &
        SP=$!

        T0=$(date +%s.%N)
        out=$(nixglhost -- ./"$BIN" "$P_NUM" "$P_DIM" "$P_SPAWN" "$P_PATH" "$P_PROB" "$P_TPB")
        T1=$(date +%s.%N)

        kill "$SP" 2>/dev/null || true
        wait "$SP" 2>/dev/null || true

        ptime=$(echo "$out" | grep "Tempo de execução" | grep -oE "[0-9]+(\.[0-9]+)?" | head -1 || true)
        ptime="${ptime:-NA}"

        tail -n +2 "$RUNSAMP" | awk -F, -v b="$BLK" -v r="$rep" '"'"'{print b","r","$1","$2}'"'"' >> "$ALL_SAMPLES"

        awk -F, -v blk="$BLK" -v rep="$rep" -v t0="$T0" -v t1="$T1" -v progt="$ptime" -v idle="$idle_w" '"'"'
            BEGIN { c=0 }
            NR>1 { t[c]=$1; p[c]=$2; psum+=$2; if ($2>pmax) pmax=$2; c++ }
            END {
                e=0; ne=0
                for (i=1; i<c; i++) {
                    dt = t[i]-t[i-1]
                    e  += dt * (p[i]+p[i-1]) / 2.0
                    ne += dt * ((p[i]-idle)+(p[i-1]-idle)) / 2.0
                }
                pmean = (c>0) ? psum/c : 0
                printf "%s,%s,%s,%.3f,%d,%s,%.2f,%.2f,%.2f,%.2f\n", \
                       blk, rep, progt, (t1-t0), c, idle, e, ne, pmean, pmax
            }
        '"'"' "$RUNSAMP" | tee -a "$ECSV"
    done
done

echo "Concluído. Energia limpa por BLK em $LOCAL_RESULTS_DIR/energy_clean.csv"
'
