# tests/

Тесты компилятора (Zenith .z программы). Каждая программа — самодостаточная:
`app console` в шапке, без `use`/`@import`.

Запуск (нужен bootstrap-хост `build/linux/zenith`):

    sh tests/run_tests.sh

Для каждого .z проверяются все три бэкенды:
- .elf — дефолт (`zenith f -o base`), программа компилируется и запускается
  (timeout 10, rc 0); для файлов `*_lib` (без main) запуск пропускается;
- .so — `--lib` (`zenith f --lib -o base`);
- .ko — `--ko` (`zenith f --ko -o base`);
- thread_ops пропускается для .ko: thread builtins недоступны в driver-режиме.

Тесты по фичам:
- int_ops.z — арифметика int (проц., минус, div, mod, битовые, сдвиги, сравнения, унарный минус)
- float_ops.z — float (сложение, умножение, сравнение, itof/ftoi)
- string_ops.z — строки (print(string), println, литералы, функция-возврат string)
- array_ops.z — статический массив [N]int, обращения arr[i]
- control_flow.z — while, if/else, for
- control_more.z — switch/case, loop, break, continue
- functions.z — функции с параметрами
- overloading.z — перегрузки (add(3,4), add(5))
- struct_ops.z — структуры (поля, присваивания)
- thread_ops.z — thread_spawn/join/count/alive/yield/sleep, mutex_lock/trylock/unlock
- try_catch.z — try/catch/throw
- alloc_free.z — билтины alloc/free (память через ptr<int>)
- ptr_ops.z — ptr<int>, разыменование *p, адрес &x
- bool_const.z — bool (true/false), const
- so_lib.z, ko_lib.z — библиотеки без main (.so через --lib, .ko через --ko)

Плюс: -j<n> проверяется вручную (`zenith prog.z -j5 -o prog`).
