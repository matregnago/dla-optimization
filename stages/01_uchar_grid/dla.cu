#include <iostream>
#include <vector>
#include <string>
#include <ctime>
#include <chrono>
#include <algorithm>
#include <cuda_runtime.h>
#include <curand_kernel.h>

using namespace std;

int DIM = 500;
int SPAWN_DIST = 10;
float AGGREG_PROB = 1.0f;
int PATH_LENGTH = 1000;
int NUM_PARTICLES = 2000;
int THREADS_PER_BLOCK = 256;

const int STEPS_PER_BATCH = 100;

struct Point {
    int x, y, z;
    int steps;
    bool active;

    __host__ __device__ Point() : x(0), y(0), z(0), steps(0), active(false) {}
    __host__ __device__ Point(int _x, int _y, int _z) : x(_x), y(_y), z(_z), steps(0), active(true) {}
};


__global__ void initRNG(curandState *states, unsigned long seed, int n) {
    int tid = blockIdx.x * blockDim.x + threadIdx.x;
    if (tid < n) {
        curand_init(seed + tid * 137ULL, tid, 0, &states[tid]);
    }
}

__device__ __forceinline__ unsigned char atomicCAS_uchar(
    unsigned char* address, unsigned char compare, unsigned char val
) {
    unsigned int* base  = (unsigned int*)((size_t)address & ~(size_t)3);
    unsigned int  shift = ((size_t)address & 3u) * 8u;
    unsigned int  mask  = 0xFFu << shift;

    unsigned int old = *base;
    while (true) {
        unsigned char cur = (unsigned char)((old >> shift) & 0xFFu);
        if (cur != compare) return cur;
        unsigned int newword = (old & ~mask) | ((unsigned int)val << shift);
        unsigned int prev = atomicCAS(base, old, newword);
        if (prev == old) return compare;
        old = prev;
    }
}

__global__ void randomWalk(
    Point* particles,
    curandState* states,
    unsigned char* grid,
    Point* frozen_points,
    int* frozen_count,
    int dim,
    int spawn_distance,
    float aggreg_prob,
    int path_length,
    int num_particles,
    int target_frozen,
    int steps_per_batch
) {
    int tid = blockIdx.x * blockDim.x + threadIdx.x;
    if (tid >= num_particles) return;

    curandState localState = states[tid];
    Point p = particles[tid];

    int spawn_range = dim - 2 * spawn_distance;

    while (true) {
        if (tid % 32 == 0) {
            __threadfence();
            if (atomicAdd(frozen_count, 0) >= target_frozen) {
                break;
            }
        }

        if (!p.active) {
            if (atomicAdd(frozen_count, 0) >= target_frozen) {
                break;
            }

            int side = curand(&localState) % 6;

            switch(side) {
                case 0:
                    p.x = spawn_distance;
                    p.y = spawn_distance + curand(&localState) % spawn_range;
                    p.z = spawn_distance + curand(&localState) % spawn_range;
                    break;
                case 1:
                    p.x = dim - spawn_distance - 1;
                    p.y = spawn_distance + curand(&localState) % spawn_range;
                    p.z = spawn_distance + curand(&localState) % spawn_range;
                    break;
                case 2:
                    p.y = spawn_distance;
                    p.x = spawn_distance + curand(&localState) % spawn_range;
                    p.z = spawn_distance + curand(&localState) % spawn_range;
                    break;
                case 3:
                    p.y = dim - spawn_distance - 1;
                    p.x = spawn_distance + curand(&localState) % spawn_range;
                    p.z = spawn_distance + curand(&localState) % spawn_range;
                    break;
                case 4:
                    p.z = spawn_distance;
                    p.x = spawn_distance + curand(&localState) % spawn_range;
                    p.y = spawn_distance + curand(&localState) % spawn_range;
                    break;
                case 5:
                    p.z = dim - spawn_distance - 1;
                    p.x = spawn_distance + curand(&localState) % spawn_range;
                    p.y = spawn_distance + curand(&localState) % spawn_range;
                    break;
            }

            p.active = true;
            p.steps = 0;
        }

        for (int batch = 0; batch < steps_per_batch && p.active; batch++) {
            int dir = (int)(curand_uniform(&localState) * 6.0f);
            int dx = (dir == 0) - (dir == 1);
            int dy = (dir == 2) - (dir == 3);
            int dz = (dir == 4) - (dir == 5);

            p.x += dx;
            p.y += dy;
            p.z += dz;
            p.steps++;

            if (p.x < 0 || p.x >= dim || p.y < 0 || p.y >= dim ||
                p.z < 0 || p.z >= dim || p.steps > path_length) {
                p.active = false;
                break;
            }

            int idx = p.z * dim * dim + p.y * dim + p.x;
            unsigned char current_val = grid[idx];

            bool near_docking = (current_val == 1);

            if (!near_docking && current_val == 0) {
                int dx_arr[6] = {1, -1, 0, 0, 0, 0};
                int dy_arr[6] = {0, 0, 1, -1, 0, 0};
                int dz_arr[6] = {0, 0, 0, 0, 1, -1};

                for (int i = 0; i < 6 && !near_docking; i++) {
                    int nx = p.x + dx_arr[i];
                    int ny = p.y + dy_arr[i];
                    int nz = p.z + dz_arr[i];

                    if (nx >= 0 && nx < dim && ny >= 0 && ny < dim &&
                        nz >= 0 && nz < dim) {
                        int nidx = nz * dim * dim + ny * dim + nx;
                        if (grid[nidx] == 1) {
                            near_docking = true;
                        }
                    }
                }
            }

            if (near_docking && current_val == 1) {
                float prob = curand_uniform(&localState);
                if (prob <= aggreg_prob) {
                    unsigned char old = atomicCAS_uchar(&grid[idx], 1, 2);

                    if (old == 1) {
                        int slot = atomicAdd(frozen_count, 1);

                        if (slot < target_frozen) {
                            frozen_points[slot] = p;

                            int dx_arr[6] = {1, -1, 0, 0, 0, 0};
                            int dy_arr[6] = {0, 0, 1, -1, 0, 0};
                            int dz_arr[6] = {0, 0, 0, 0, 1, -1};

                            for (int i = 0; i < 6; i++) {
                                int nx = p.x + dx_arr[i];
                                int ny = p.y + dy_arr[i];
                                int nz = p.z + dz_arr[i];

                                if (nx >= 0 && nx < dim && ny >= 0 && ny < dim &&
                                    nz >= 0 && nz < dim) {
                                    int nidx = nz * dim * dim + ny * dim + nx;
                                    atomicCAS_uchar(&grid[nidx], 0, 1);
                                }
                            }
                        }

                        p.active = false;
                        break;
                    }
                }
            }
        }

        __threadfence();
    }

    states[tid] = localState;
    particles[tid] = p;
}

void printUsage(const char* prog) {
    cout << "Uso: " << prog << " <num_particulas> <dim_grid> <dist_spawn> <passos_caminho> <prob_agregacao> <threads_por_bloco>" << endl;
    cout << "\nExemplo:" << endl;
    cout << "  " << prog << " 2000 500 10 1000 1.0 256" << endl;
}

int main(int argc, char* argv[]) {
    if (argc != 7) {
        printUsage(argv[0]);
        return 1;
    }

    try {
        NUM_PARTICLES = stoi(argv[1]);
        DIM = stoi(argv[2]);
        SPAWN_DIST = stoi(argv[3]);
        PATH_LENGTH = stoi(argv[4]);
        AGGREG_PROB = stof(argv[5]);
        THREADS_PER_BLOCK = stoi(argv[6]);

        if (NUM_PARTICLES <= 0 || DIM <= 0 || SPAWN_DIST < 0 ||
            PATH_LENGTH <= 0 || AGGREG_PROB < 0.0 || AGGREG_PROB > 1.0 ||
            SPAWN_DIST >= DIM/2 || THREADS_PER_BLOCK <= 0 || THREADS_PER_BLOCK > 1024
        ) {
            cerr << "Parâmetros inválidos!" << endl;
            cerr << "Threads por bloco deve estar entre 1 e 1024." << endl;
            return 1;
        }

        srand(time(NULL));
        int spawning_dist = DIM / 2 - SPAWN_DIST;

        auto start = chrono::high_resolution_clock::now();

        Point *d_particles;
        curandState *d_states;
        unsigned char *d_grid;
        int *d_frozen_count;
        Point *d_frozen_points;

        size_t grid_size = (size_t)DIM * DIM * DIM * sizeof(unsigned char);

        cudaMalloc(&d_particles, NUM_PARTICLES * sizeof(Point));
        cudaMalloc(&d_states, NUM_PARTICLES * sizeof(curandState));
        cudaMalloc(&d_grid, grid_size);
        cudaMalloc(&d_frozen_points, NUM_PARTICLES * sizeof(Point));
        cudaMalloc(&d_frozen_count, sizeof(int));

        cudaMemset(d_grid, 0, grid_size);
        cudaMemset(d_frozen_count, 0, sizeof(int));

        int center = DIM / 2;
        Point seed(center, center, center);
        vector<Point> h_frozen = {seed};

        int idx_seed = center * DIM * DIM + center * DIM + center;
        unsigned char val_frozen = 2;
        cudaMemcpy(d_grid + idx_seed, &val_frozen, sizeof(unsigned char), cudaMemcpyHostToDevice);

        int dx[6] = {1, -1, 0, 0, 0, 0};
        int dy[6] = {0, 0, 1, -1, 0, 0};
        int dz[6] = {0, 0, 0, 0, 1, -1};
        for (int i = 0; i < 6; i++) {
            int nx = center + dx[i];
            int ny = center + dy[i];
            int nz = center + dz[i];
            int nidx = nz * DIM * DIM + ny * DIM + nx;
            unsigned char val_dock = 1;
            cudaMemcpy(d_grid + nidx, &val_dock, sizeof(unsigned char), cudaMemcpyHostToDevice);
        }

        int blocks = (NUM_PARTICLES + THREADS_PER_BLOCK - 1) / THREADS_PER_BLOCK;

        int init_blocks = (NUM_PARTICLES + THREADS_PER_BLOCK - 1) / THREADS_PER_BLOCK;
        initRNG<<<init_blocks, THREADS_PER_BLOCK>>>(d_states, time(NULL), NUM_PARTICLES);
        cudaDeviceSynchronize();

        vector<Point> h_particles(NUM_PARTICLES);
        for (int i = 0; i < NUM_PARTICLES; i++) {
            int side = rand() % 6;
            int range = DIM - 2 * spawning_dist;
            Point p;
            switch(side) {
                case 0: p = Point(spawning_dist, spawning_dist + rand() % range, spawning_dist + rand() % range); break;
                case 1: p = Point(DIM - spawning_dist - 1, spawning_dist + rand() % range, spawning_dist + rand() % range); break;
                case 2: p = Point(spawning_dist + rand() % range, spawning_dist, spawning_dist + rand() % range); break;
                case 3: p = Point(spawning_dist + rand() % range, DIM - spawning_dist - 1, spawning_dist + rand() % range); break;
                case 4: p = Point(spawning_dist + rand() % range, spawning_dist + rand() % range, spawning_dist); break;
                case 5: p = Point(spawning_dist + rand() % range, spawning_dist + rand() % range, DIM - spawning_dist - 1); break;
            }
            h_particles[i] = p;
        }
        cudaMemcpy(d_particles, h_particles.data(), NUM_PARTICLES * sizeof(Point), cudaMemcpyHostToDevice);

        cout << "\nIniciando a simulação..." << endl;

        randomWalk<<<blocks, THREADS_PER_BLOCK>>>(
            d_particles,
            d_states,
            d_grid,
            d_frozen_points,
            d_frozen_count,
            DIM,
            spawning_dist,
            AGGREG_PROB,
            PATH_LENGTH,
            NUM_PARTICLES,
            NUM_PARTICLES,
            STEPS_PER_BATCH
        );

        cudaDeviceSynchronize();

        cout << "\nSimulação finalizada!" << endl;

        int final_count;
        cudaMemcpy(&final_count, d_frozen_count, sizeof(int), cudaMemcpyDeviceToHost);

        final_count = min(final_count, NUM_PARTICLES);

        vector<Point> h_frozen_from_gpu(final_count);
        cudaMemcpy(h_frozen_from_gpu.data(), d_frozen_points,
                   final_count * sizeof(Point), cudaMemcpyDeviceToHost);

        for (int i = 0; i < final_count; i++) {
            h_frozen.push_back(h_frozen_from_gpu[i]);
        }

        auto end = chrono::high_resolution_clock::now();
        auto duration = chrono::duration_cast<chrono::milliseconds>(end - start);
        cout << "\nResultados" << endl;
        cout << "Tempo de execução: " << (duration.count() / 1000.0) << " segundos" << endl;
        cout << "Partículas congeladas: " << final_count << endl;
        cout << "Total de pontos: " << h_frozen.size() << endl;

        cudaFree(d_particles);
        cudaFree(d_states);
        cudaFree(d_grid);
        cudaFree(d_frozen_points);
        cudaFree(d_frozen_count);

    } catch (const exception& e) {
        cerr << "Erro: " << e.what() << endl;
        return 1;
    }

    return 0;
}

