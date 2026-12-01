# FactorySVD

Mod de Factorio **2.1** (Lua) + motor matemático (Python) que representa una fábrica como matriz de
producción/consumo A y la analiza, diagnostica y optimiza con SVD (A = UΣVᵀ). **Estado: Fases 1-4 y 6 (interfaz).**

## Funcionamiento
- **Recolección** repartida en ticks (máquinas, ingredientes que faltan, cofres normales y de bots, estadísticas, historial).
- **Análisis automático** (cada N minutos o al pulsar «Actualizar datos»): matriz A, SVD (rango, condicionamiento, componentes,
  dependencias), actividad real por mínimos cuadrados acotados, eficiencia en el tiempo.
- **Diagnóstico** con causa raíz y evidencia: cuellos de botella, recursos insuficientes, logística de cofres, infrautilizadas,
  desequilibrios, capacidad casi saturada.
- **Optimización** desde el panel: producción máxima posible y ampliación mínima (máquinas adicionales), verificada contra todas las restricciones.
- **Interfaz** con Resumen, Diagnóstico, Estructura (SVD), Optimización y Avanzado (`docs/GUI.md`). El panel está pensado
  para leerse sin saber matemáticas: primero el estado general y qué mirar, después los detalles técnicos. La interfaz y los
  textos del análisis siguen el idioma del jugador (`locale/en` y `locale/es`): inglés principal y español si el juego está en español.
- **Motor Python externo** (opcional): los mismos análisis más experimentos con gráficos; sirve además como referencia para validar el motor en Lua.

## La matemática, contada desde la fábrica

### 1. La fábrica es la matriz

Pon una fila por cada ítem o fluido y una columna por cada **proceso** (una receta con un bonus de productividad concreto).
La casilla `A[i][j]` responde a una pregunta:

> si el proceso `j` se realiza a **una unidad de velocidad de crafteo**, ¿cuántas unidades por segundo del ítem `i`
> aparecen (positivo) o desaparecen (negativo)?

Por ejemplo, el cable de cobre: 1 placa de cobre → 2 cables en 0,5 s. A una unidad de velocidad, esa columna aporta
**+4 cables/s** y **−2 placas de cobre/s**. Si tienes un ensamblador a 0,75 y otro a 1,25, no hacen falta dos columnas:
como la receta es la misma, las columnas son proporcionales y se fusionan. La **capacidad** del proceso es la suma de sus
velocidades, 2,0. Así, `x_j` son las unidades de velocidad activas (`0 ≤ x_j ≤ capacidad_j`) y el balance neto de toda la
fábrica es `A·x`.

¿Y por qué separar por productividad? Porque los módulos de productividad cambian la proporción entre lo que entra y lo que
sale. Dos máquinas con la misma receta pero distinta productividad ya no son columnas proporcionales, así que cada combinación
receta × productividad es un proceso distinto.

### 2. Qué descompone la SVD

La SVD factoriza `A = U·Σ·Vᵀ`. En cristiano: busca unas **direcciones independientes** de producción/consumo y ordena cuánto
pesa cada una.

- Los **valores singulares** `σ₁ ≥ σ₂ ≥ ...` miden la fuerza de cada dirección. El primero suele ser la "corriente principal"
  de la fábrica; los siguientes, patrones más pequeños.
- El **rango** es cuántos procesos aportan algo distinto. Si `rango < número de procesos`, hay **dependencias lineales**:
  combinaciones de procesos que, sumadas, no cambian el balance neto. Pueden ser rutas alternativas para fabricar lo mismo,
  ciclos de recetas o procesos redundantes.
- El **núcleo** (`ker A`) da esas combinaciones de forma explícita: cada línea `0 = ...` dice qué procesos puedes subir y bajar
  a la vez sin alterar el neto.
- El **condicionamiento** `κ = σ₁/σ_r` mide cuánto se amplifican los errores. Un `κ` alto significa que pequeños cambios en los
  datos pueden mover mucho la solución: la fábrica es "frágil" desde el punto de vista numérico, no necesariamente mala.
- La **energía** de cada componente es `σ²`. El número `k95` dice cuántas componentes hacen falta para explicar el 95 % de la
  energía total. Si son pocas, la fábrica se puede resumir en unas pocas direcciones; si son muchas, no hay un patrón dominante.

Dicho de otro modo: `U` mezcla ítems (qué productos se mueven juntos), `V` mezcla procesos (qué recetas se mueven juntas) y `Σ`
dice cuánto importa cada mezcla. La SVD describe la **estructura** de la fábrica; no dice qué máquina está parada ni por qué.

### 3. Por qué equilibramos la matriz

Las unidades físicas no son comparables: un fluido puede ir a 100 ud/s y un módulo a 0,1 ud/s. Si se calcula el condicionamiento
sobre `A` tal cual, el número depende de si mides en ud/s o en ud/min. Para que `κ` signifique algo, se cambia de variable:

```
u_j = x_j / capacidad_j          (utilización, entre 0 y 1)
r_i = max_j |A_ij| · capacidad_j (flujo máximo del ítem i)
A_s = D⁻¹ · A · diag(capacidad),  con D = diag(r)
```

Así cada fila se mide como fracción de su flujo máximo y cada columna como utilización. `|A_s| ≤ 1`. El condicionamiento de
`A_s` es el que mostramos como **equilibrado (el fiable)**; el de `A` sin escalar se muestra solo para comparar.

### 4. ¿Cuánto está trabajando de verdad?

La foto de estados dice qué máquinas están trabajando en ese instante, pero no cuánto producen de media. Para eso usamos las
estadísticas de producción: entre dos muestras, `p_i` = producido/s y `c_i` = consumido/s. Buscamos las velocidades activas `x`
que mejor explican esas tasas:

```
min ‖ W · ([A⁺; A⁻]·x − [p; c]) ‖²    con  0 ≤ x ≤ capacidad
```

donde `A⁺` es la parte que produce, `A⁻` la parte que consume (cambiada de signo) y `W` pesa cada fila por `1/flujo máximo`
para que un fluido no aplaste a un módulo. Es un problema de **mínimos cuadrados con cotas** (BVLS en Python, descenso de
coordenadas proyectado en Lua).

Si una receta solo produce o consume fluidos y no hay estadísticas de fluidos, su fila no aparece: el proceso queda
**no identificable** y no se inventa su valor. La eficiencia se calcula como `Σx / Σcapacidad` sobre los procesos identificables,
en ventanas de al menos 60 s; si un contador baja (recarga, cambio de partida), la ventana se descarta.

### 5. El plan de mejora es un problema lineal

Con `A` y `x`, las restricciones son lineales:

- **objetivo**: `(A·x)_i ≥ objetivo_i`
- **materia prima externa**: `(A·x)_i ≥ −disponibilidad_i` (o sin cota si la disponibilidad es infinita)
- **resto de ítems**: `(A·x)_i ≥ 0` (no se puede gastar más de lo producido)
- **capacidad**: `0 ≤ x_j ≤ capacidad_j`

Con eso se plantean dos preguntas:

1. **Producción máxima**: `max t` tal que `(A·x)_k ≥ t·d_k` para la mezcla que te interesa, con las restricciones comunes y
   `0 ≤ x ≤ capacidad`. `t` es la tasa máxima alcanzable.
2. **Ampliación mínima**: `min Σ w_j·e_j` tal que `(A·x) ≥ objetivos` y `x_j ≤ capacidad_j + e_j`, con `x, e ≥ 0`. Cada `e_j`
   son las unidades de velocidad que habría que **añadir** al proceso `j`; el número de máquinas es
   `ceil(e_j / velocidad de la máquina más rápida de ese proceso)`.

Ambos son problemas de **programación lineal**. El LP es degenerado: puede haber muchas soluciones con el mismo óptimo. Por eso
se resuelve en dos etapas: primero se busca el óptimo (`t*` o la ampliación mínima) y después se minimiza la actividad total con
ese óptimo fijado. Así no se recomienda subir procesos que no hacen falta.

Los **precios sombra** (variables duales) dicen qué restricción está limitando: si pudieras relajar una unidad de esa restricción,
el objetivo mejoraría aproximadamente ese valor. Y toda solución se **verifica a posteriori** contra capacidad y recursos; si
viola algo, no se muestra como factible.

### 6. El diagnóstico no sale del SVD

La SVD describe la estructura de `A`, no el estado de la fábrica. Un proceso puede ser perfectamente independiente y estar parado
por falta de energía. Por eso los cuellos de botella se buscan con datos reales:

- estados de las máquinas (trabajando, sin ingredientes, salida llena, sin energía/combustible),
- el ingrediente que falta en cada máquina parada,
- tasas observadas de producción y consumo,
- inventarios de cofres (stock, pedidos, huecos libres).

Con eso se construye un árbol de decisión sobre las cuotas de capacidad de los productores: ¿están saturados? ¿les falta algo
aguas arriba? ¿tienen la salida llena? ¿es un problema de transporte o de distribución? Cada veredicto lleva su evidencia
numérica y se encadena hasta la causa raíz. Los umbrales son constantes explícitas y ajustables del módulo de diagnóstico.

### 7. Qué se usa para qué

| Pregunta                                | Herramienta                  | Dónde se ve           |
| --------------------------------------- | ---------------------------- | --------------------- |
| ¿Cuántos procesos independientes tengo? | rango de `A`                 | Estructura (SVD)      |
| ¿Qué procesos son redundantes?          | núcleo de `A`                | Estructura (SVD)      |
| ¿Qué tan frágil es el análisis?         | condicionamiento equilibrado | Estructura (SVD)      |
| ¿Cuánto trabajo de verdad?              | mínimos cuadrados acotados   | Resumen / Diagnóstico |
| ¿Qué me limita?                         | LP + precios sombra          | Optimización          |
| ¿Qué está roto ahora?                   | estados + evidencia          | Diagnóstico           |
|                                         |                              |                       |

### 8. Cómo se calcula (sin magia)

- **Python**: SVD de LAPACK (`np.linalg.svd`), LP con HiGHS (`scipy.optimize.linprog`) y mínimos cuadrados con BVLS
  (`lsq_linear`). No se forma `AᵀA` ni se invierte nada.
- **Lua**: SVD de Jacobi unilateral, símplex denso en dos fases y mínimos cuadrados acotados por descenso de coordenadas
  proyectado. Todo es **incremental**: cada algoritmo avanza una cantidad acotada de operaciones por tick y su estado vive en
  `storage`, así que el juego no se bloquea y el cálculo sobrevive a guardar/cargar.

## Instalación
Copia `factorysvd_2.0.0.zip` (sin descomprimir) a la carpeta `mods` de Factorio 2.1 y actívalo. Panel: botón **SVD** o Ctrl+Mayús+F.

## Uso del motor Python (opcional)
```
cd engine
python3 -m unittest discover -s tests
python3 -m factorysvd analyze|diagnose|optimize export.json [--prev anterior.json]
python3 -m factorysvd gui-payload export.json --out payload.txt     # para pegar en la pestaña Avanzado
python3 -m factorysvd experiments --out experiments_out
```
Para que el mod escriba `export.json`: ajuste «escribir también export.json» o comando `/factorysvd-export`.
Pruebas del mod en Lua: `texlua tests_lua/test_numeric.lua` (y `test_parity`, `test_mod_flow`, `test_mock_selfcheck`);
los datos de referencia se regeneran con `tools/make_lua_testdata.py` y `tools/make_lua_parity.py`.

## Limitaciones
- Foto instantánea de estados: confirma los hallazgos con varios análisis.
- Sin inventarios de máquinas, cintas, tanques ni robots en vuelo; sin estadísticas de fluidos (recetas solo de fluidos: utilización no identificable).
- La logística (cintas, distancias, buffers) no se modela en la optimización.
- Bases muy grandes: el análisis es más lento (siempre repartido en ticks). Solo un jugador razonado.
