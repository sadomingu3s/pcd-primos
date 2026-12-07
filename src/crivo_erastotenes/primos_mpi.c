/*
  primos_mpi.c

  Contagem de numeros primos com Crivo de Eratostenes e MPI
  (paralelismo de dados: decomposicao do intervalo em blocos).

  Adaptado da versao serial da solucao 2 do trabalho pratico 4,
  autor: Fernando Antonio Fernandes Junior
  (https://homepages.dcc.ufmg.br/~nivio/cursos/pa06/).

  Compilacao: mpicc -O2 primos_mpi.c -o primos_mpi -lm
  Execucao:   mpirun -np 4 ./primos_mpi 1000000000
*/

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <errno.h>
#include <mpi.h>

#define FALSE 0
#define TRUE 1

unsigned long long crivo_mpi(unsigned long long n, int rank, int num_procs) {
    if (n < 2) return 0;

    unsigned long long max_fator = (unsigned long long)sqrt((double)n);

    // Corrige possiveis imprecisoes da raiz quadrada.
    while (max_fator > n / max_fator) max_fator--;
    while (max_fator + 1 <= n / (max_fator + 1)) max_fator++;

    // Divide o intervalo [2, n] entre os processos.
    unsigned long long total = n - 1;
    unsigned long long base_tam = total / num_procs;
    unsigned long long resto = total % num_procs;
    unsigned long long r = (unsigned long long)rank;

    unsigned long long tamanho = base_tam + (r < resto ? 1 : 0);

    // Ignora processos que nao possuem numeros para verificar.
    if (tamanho == 0) return 0;

    unsigned long long inicio = 2 + r * base_tam +
                                (r < resto ? r : resto);

    unsigned long long fim = inicio + (tamanho - 1);

    // Verifica os limites de alocacao de memoria.
    if (tamanho > SIZE_MAX || max_fator + 1 > SIZE_MAX) {
        MPI_Abort(MPI_COMM_WORLD, 1);
    }

    // Aloca e inicializa os vetores com FALSE.
    unsigned char *base = calloc(max_fator + 1, sizeof(unsigned char));
    unsigned char *lista = calloc(tamanho, sizeof(unsigned char));

    if (base == NULL || lista == NULL) {
        fprintf(stderr, "Processo %d: erro ao alocar memoria\n", rank);

        free(base);
        free(lista);

        MPI_Abort(MPI_COMM_WORLD, 1);
    }

    // Cada processo calcula os fatores primos ate sqrt(n).
    for (unsigned long long fator = 2;
         fator <= max_fator / fator; fator++) {

        if (base[fator] == FALSE) {
            for (unsigned long long i = fator * fator;
                 i <= max_fator; i += fator) {

                base[i] = TRUE;
            }
        }
    }

    // Marca os multiplos dos fatores primos no intervalo local.
    for (unsigned long long fator = 2; fator <= max_fator; fator++) {

        if (base[fator] == TRUE) continue;

        unsigned long long indice = fator * fator;

        // Encontra o primeiro multiplo dentro do intervalo.
        if (indice < inicio) {
            unsigned long long mod = inicio % fator;
            unsigned long long ajuste = (mod == 0 ? 0 : fator - mod);

            if (ajuste > fim - inicio) continue;

            indice = inicio + ajuste;
        }

        while (indice <= fim) {
            lista[indice - inicio] = TRUE;

            // Evita overflow na soma do indice.
            if (fim - indice < fator) break;

            indice += fator;
        }
    }

    // Conta os numeros primos do intervalo local.
    unsigned long long contador = 0;

    for (unsigned long long i = 0; i < tamanho; i++) {
        if (lista[i] == FALSE) {
            contador++;
        }
    }

    free(base);
    free(lista);

    return contador;
}

int main(int argc, char *argv[]) {
    int rank, num_procs;

    MPI_Init(&argc, &argv);

    MPI_Comm_rank(MPI_COMM_WORLD, &rank);
    MPI_Comm_size(MPI_COMM_WORLD, &num_procs);

    if (argc != 2) {
        if (rank == 0) {
            fprintf(stderr, "Uso: %s <n>\n", argv[0]);
        }

        MPI_Finalize();
        return 1;
    }

    // Converte e valida o valor informado.
    char *endptr;
    errno = 0;

    unsigned long long max = strtoull(argv[1], &endptr, 10);

    if (errno != 0 || endptr == argv[1] || *endptr != '\0' ||
        argv[1][0] < '0' || argv[1][0] > '9') {

        if (rank == 0) {
            fprintf(stderr, "Valor de N invalido.\n");
        }

        MPI_Finalize();
        return 1;
    }

    // Sincroniza os processos antes de iniciar a medicao.
    MPI_Barrier(MPI_COMM_WORLD);

    double start_time = MPI_Wtime();

    unsigned long long primos_locais = crivo_mpi(max, rank, num_procs);
    unsigned long long total_primos = 0;

    // Soma as contagens locais de todos os processos.
    MPI_Reduce(&primos_locais, &total_primos, 1,
               MPI_UNSIGNED_LONG_LONG, MPI_SUM, 0, MPI_COMM_WORLD);

    double end_time = MPI_Wtime();

    double tempo_local = end_time - start_time;
    double tempo_total = 0;

    // Seleciona o maior tempo de execucao entre os processos.
    MPI_Reduce(&tempo_local, &tempo_total, 1,
               MPI_DOUBLE, MPI_MAX, 0, MPI_COMM_WORLD);

    if (rank == 0) {
        printf("PARALELO - MPI\n");
        printf("N: %llu \t Processos: %d \t Quantidade de primos: %llu \t Tempo(s): %lf\n",
               max, num_procs, total_primos, tempo_total);
    }

    MPI_Finalize();

    return 0;
}