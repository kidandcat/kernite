# Semilla C99 de bootstrap (`bootstrap/qttc.c`)

`bootstrap/qttc.c` es la salida C99 en punto fijo del propio compilador autohospedado (`selfhost/qttc.qtt`).
Permite compilar `stage0` directamente con cualquier compilador ISO C99 (`cc`, `gcc`, `clang`, `zig cc`), sin depender de Rust ni de ningún otro compilador previo.

## Verificación del bootstrap

El script [`../bootstrap.sh`](../bootstrap.sh) realiza el ciclo completo:

1. Compila `bootstrap/qttc.c` con `$CC -std=c99 -Wall -Werror -pedantic -O2` → `build/stage0`.
2. `build/stage0` compila `selfhost/qttc.qtt` → `build/stage1.c` → `build/stage1`.
3. `build/stage1` compila `selfhost/qttc.qtt` → `build/stage2.c` → `build/stage2`.
4. Comprueba igualdad bit a bit: `stage1.c == stage2.c == bootstrap/qttc.c`.
5. Ejecuta toda la suite de tests en [`../tests/run_tests.sh`](../tests/run_tests.sh) usando `build/stage2`.

## Cómo regenerar `bootstrap/qttc.c` tras modificar `selfhost/*.qtt`

Cuando cambies el compilador en `selfhost/*.qtt`, la nueva salida diferirá de la semilla anterior hasta completar una transición de 2 etapas y alcanzar el nuevo punto fijo:

```sh
mkdir -p build/regen

# 1. Compilar stage0 desde la semilla actual
cc -std=c99 -Wall -Werror -pedantic -O2 bootstrap/qttc.c -o build/regen/stage0

# 2. Primera generación con el compilador anterior
./build/regen/stage0 build selfhost/qttc.qtt -o build/regen/new1.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new1.c -o build/regen/new1

# 3. Segunda y tercera generación (punto fijo del nuevo compilador)
./build/regen/new1 build selfhost/qttc.qtt -o build/regen/new2.c
cc -std=c99 -Wall -Werror -pedantic -O2 build/regen/new2.c -o build/regen/new2
./build/regen/new2 build selfhost/qttc.qtt -o build/regen/new3.c

# 4. Verificar que el nuevo compilador alcanza punto fijo bit a bit
cmp build/regen/new2.c build/regen/new3.c

# 5. Actualizar la semilla y validar bootstrap completo + tests
cp build/regen/new2.c bootstrap/qttc.c
rm -rf build/regen
./bootstrap.sh
```
