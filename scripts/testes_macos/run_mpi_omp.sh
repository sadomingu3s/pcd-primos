#!/bin/bash
# Compara SOMENTE tempo de execução: serial (baseline) vs OpenMP (static/dynamic/guided) vs MPI.
# Sem powermetrics, sem sudo, sem variar otimização (uma só, OPT).
#
# Uso (de qualquer pasta; o script descobre a raiz do repositório):
#   ./scripts/run_omp_mpi.sh
#   NS="100000000" REPS=2 ./scripts/run_omp_mpi.sh      # teste rápido
#
# Saída: data/resultados_omp_mpi/tempos.csv  ->  impl,n,procs,rep,time_s
#   serial  : procs = 0   (baseline "sem paralelismo")
#   omp_*   : procs = nº de threads (1,2,4,8)
#   mpi     : procs = nº de processos (1,2,4,8), sempre com 8 slots/cores disponíveis
#
# Suposições sobre a linha de comando dos programas (ajuste abaixo se forem diferentes):
#   serial.c     : ./serial <n>
#   omp_*.c      : ./omp_x <n> <chunk> <threads>        (igual aos testes anteriores)
#   primos_mpi.c : mpirun -np <p> ./primos_mpi <n> [MPI_EXTRA_ARGS]
# O tempo é lido da saída do próprio programa (última ocorrência de "Tempo...: <número>").

set -u

# Raiz do repositório: sobe a partir da pasta do script até achar src/crivo_erastotenes
# (funciona em scripts/, scripts/testes_macos/ etc.). Pode forçar com ROOT=/caminho.
if [ -z "${ROOT:-}" ]; then
    ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    while [ "$ROOT" != "/" ] && [ ! -d "$ROOT/src/crivo_erastotenes" ]; do
        ROOT="$(dirname "$ROOT")"
    done
fi
SRC_DIR="$ROOT/src/crivo_erastotenes"
if [ ! -d "$SRC_DIR" ]; then
    echo "❌ Não achei src/crivo_erastotenes a partir de $(dirname "${BASH_SOURCE[0]}"). Use ROOT=/caminho/do/repo."
    exit 1
fi
BIN_DIR="$ROOT/bin"
OUT_DIR="${OUT_DIR:-$ROOT/data/resultados_omp_mpi}"
CSV="${CSV:-$OUT_DIR/tempos.csv}"

NS=(${NS:-100000000 1000000000 10000000000})
PROCS=(${PROCS:-1 2 4 8})
REPS="${REPS:-10}"
OPT="${OPT:--O3}"
CHUNK="${CHUNK:-10000}"                     # chunk_size usado nos 3 schedules do OpenMP
MPI_CORES="${MPI_CORES:-8}"                 # cores/slots disponíveis para o MPI
MPI_EXTRA_ARGS="${MPI_EXTRA_ARGS:-}"        # argumentos extras do primos_mpi, depois de <n>
# OpenMPI: --host localhost:8 declara 8 slots. Para MPICH use MPI_LAUNCH="mpirun".
MPI_LAUNCH="${MPI_LAUNCH:-mpirun --host localhost:${MPI_CORES}}"

# --- Compilação (macOS usa clang + libomp do Homebrew; Linux usa gcc) -------------------
if [ "$(uname)" = "Darwin" ]; then
    CC="${CC:-clang}"
    LIBOMP="${LIBOMP:-/opt/homebrew/opt/libomp}"
    OMP_FLAGS=(-Xpreprocessor -fopenmp -I"$LIBOMP/include" -L"$LIBOMP/lib" -lomp)
else
    CC="${CC:-gcc}"
    OMP_FLAGS=(-fopenmp)
fi
MPICC="${MPICC:-mpicc}"

mkdir -p "$BIN_DIR" "$OUT_DIR"

compile() {   # $1=compilador  $2=fonte  $3=binário  $4..=flags extras
    local cc="$1" src="$2" bin="$3"; shift 3
    echo "=== Compilando $(basename "$src") ($OPT) ==="
    "$cc" "$OPT" "$src" -o "$bin" "$@" -lm || { echo "❌ Falha ao compilar $src"; exit 1; }
}

compile "$CC"    "$SRC_DIR/serial.c"        "$BIN_DIR/serial_t"
for s in static dynamic guided; do
    compile "$CC" "$SRC_DIR/omp_$s.c"       "$BIN_DIR/omp_${s}_t" "${OMP_FLAGS[@]}"
done
compile "$MPICC" "$SRC_DIR/primos_mpi.c"    "$BIN_DIR/primos_mpi_t"

# --- Execução ---------------------------------------------------------------------------
extract_time() {   # lê a saída do programa em $1 e imprime o último número após "Tempo"
    printf '%s\n' "$1" | sed -nE 's/.*[Tt]empo[^0-9]*([0-9]+([.,][0-9]+)?).*/\1/p' | tail -n 1 | tr ',' '.'
}

run_and_log() {   # $1=impl  $2=n  $3=procs  $4=rep  $5..=comando
    local impl="$1" n="$2" p="$3" rep="$4"; shift 4
    local out t
    out=$("$@" 2>&1)
    local rc=$?
    t="$(extract_time "$out")"
    if [ $rc -ne 0 ] || [ -z "$t" ]; then
        echo "  ⚠️  $impl n=$n procs=$p rep=$rep: código $rc, tempo não encontrado na saída" >&2
        t="NA"
    fi
    echo "$impl,$n,$p,$rep,$t" >> "$CSV"
}

echo "impl,n,procs,rep,time_s" > "$CSV"
export OMP_PROC_BIND=close OMP_PLACES=cores    # fixa threads em cores (ignorado no macOS)

for n in "${NS[@]}"; do
    echo "################ n=$n ################"

    for rep in $(seq 1 "$REPS"); do
        echo "▶ serial n=$n rep=$rep"
        run_and_log serial "$n" 0 "$rep" "$BIN_DIR/serial_t" "$n"
    done

    for p in "${PROCS[@]}"; do
        for impl in omp_static omp_dynamic omp_guided mpi; do
            for rep in $(seq 1 "$REPS"); do
                echo "▶ $impl n=$n procs=$p rep=$rep"
                if [ "$impl" = "mpi" ]; then
                    # shellcheck disable=SC2086
                    run_and_log mpi "$n" "$p" "$rep" \
                        $MPI_LAUNCH -np "$p" "$BIN_DIR/primos_mpi_t" "$n" $MPI_EXTRA_ARGS
                else
                    OMP_NUM_THREADS="$p" run_and_log "$impl" "$n" "$p" "$rep" \
                        env OMP_NUM_THREADS="$p" "$BIN_DIR/${impl}_t" "$n" "$CHUNK" "$p"
                fi
            done
        done
    done
done

echo ""
echo "✅ Concluído. Resultados em: $CSV"