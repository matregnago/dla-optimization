nvcc_flags := "-O3"

build:
    nvcc {{nvcc_flags}} -o initial initial.cu

exec *ARGS:
    nixglhost -- ./initial {{ARGS}}

run *ARGS: build (exec ARGS)

sync-pcad:
    rsync --verbose --progress --recursive --links --times \
    --exclude='.git/' \
    --exclude='results/' \
    --exclude='*.out' \
    --exclude='stages/*/data/' \
    ./ "pcad:~/dla/"

get-pcad:
    rsync --verbose --progress --recursive --links --times "pcad:~/dla/" ./

plot stage:
    cd "{{stage}}" && Rscript scripts/plot.R

new-stage name from:
    cp -r "{{from}}" "stages/{{name}}"
    @echo "Etapa criada em stages/{{name}} — edite dla.cu e README.md"

clean:
    rm -f initial
