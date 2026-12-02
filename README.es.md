# ⚙️FactorySVD

**Español** · [English](README.md)

> Análisis, diagnóstico y optimización de fábricas de Factorio con álgebra lineal (SVD), calculado dentro del propio juego.

![Factorio](https://img.shields.io/badge/Factorio-1.1%20%7C%202.1-orange)
![Lua](https://img.shields.io/badge/Lua-5.2-2C2D72?logo=lua&logoColor=white)
![Python](https://img.shields.io/badge/Python-3.10%2B-3776AB?logo=python&logoColor=white)
![Idioma](https://img.shields.io/badge/Idioma-Ingl%C3%A9s%20%7C%20Espa%C3%B1ol-yellow)

**FactorySVD** es un mod de optimización y eficiencia, que representa una fábrica de Factorio como una matriz de producción/consumo y la analiza con la descomposición en valores singulares (SVD). A partir de ahí responde preguntas concretas: 

- qué procesos son independientes 
- dónde está el cuello de botella 
- cuánto está trabajando de verdad la fábrica 
- qué ampliación mínima hace falta para alcanzar un objetivo

El mod incluye su propio motor matemático en Lua, repartido en ticks y persistido en la partida, así que **no necesita programas externos**. Opcionalmente, exporta un JSON que el motor Python puede analizar con más detalle y devolver un informe para pegar en el panel del juego.

---

## Contenido

- [Características](#características)
- [Versiones y compatibilidad](#versiones-y-compatibilidad)
- [Instalación](#instalación)
- [Uso en el juego](#uso-en-el-juego)
- [Capturas del juego](#capturas-del-juego)
- [Cómo funciona](#cómo-funciona)
- [La idea matemática](#la-idea-matemática)
- [Motor Python (opcional)](#motor-python-opcional)
- [Estructura del repositorio](#estructura-del-repositorio)
- [Desarrollo y pruebas](#desarrollo-y-pruebas)
- [Limitaciones](#limitaciones)
- [Licencia](#licencia)

---

## Características

- **Análisis 100 % dentro del juego.** Recolección, SVD, diagnóstico y optimización se ejecutan en Lua, repartidos en ticks para no bloquear la partida y guardados en `storage` para sobrevivir a guardar/cargar.
- **Estructura de la fábrica.** Matriz de procesos × ítems, rango, dependencias lineales, núcleo, condicionamiento equilibrado y energía de cada componente.
- **Actividad real.** Estima qué procesos están trabajando de verdad mediante mínimos cuadrados con cotas sobre las estadísticas de producción.
- **Diagnóstico con causa raíz.** Cuellos de botella, ingredientes que faltan, problemas de energía/combustible, salida llena, logística de cofres, procesos infrautilizados, desequilibrios y capacidad casi saturada, cada uno con su evidencia numérica.
- **Optimización.** Producción máxima alcanzable y ampliación mínima (máquinas adicionales) mediante programación lineal, con precios sombra y verificación posterior de la solución.
- **Interfaz en inglés y español (2.0).** El panel con pestañas, el diagnóstico, la optimización y los mensajes siguen el idioma del juego: el inglés es el idioma principal (y de reserva) y se usa español cuando el juego está en español. Factory SVD 1.0.1 mantiene su interfaz solo en español. Pestañas: Resumen, Diagnóstico, Estructura (SVD), Optimización y Avanzado.
- **Análisis automático opcional.** Cada N minutos, configurable; también se puede lanzar a mano.
- **Exportación opcional.** Escribe `script-output/factorysvd/export.json` para el motor Python y permite pegar su resultado de vuelta en la pestaña Avanzado.
- **Fábrica de prueba.** Un comando crea una pequeña línea de ensambladores para validar el mod en cualquier partida.

## Versiones y compatibilidad

| Carpeta              | Versión del mod | Factorio        | Paquete                | Estado                     |
| -------------------- | --------------- | --------------- | ---------------------- | -------------------------- |
| `Factory SVD 1.0.1/` | `1.0.1`         | 1.1.x           | `factorysvd_1.0.1.zip` | Estable, probado en 1.1.68 |
| `Factory SVD 2.0/`   | `2.0.0`         | 2.1.x (API 2.x) | `factorysvd_2.0.0.zip` | Estable, probado en 2.1.24 |
## Instalación

1. Descarga el zip de la versión que corresponda a tu Factorio:
   - Factorio **2.1**: [`factorysvd_2.0.0.zip`](factorysvd_2.0.0.zip)
   - Factorio **1.1**: [`factorysvd_1.0.1.zip`](factorysvd_1.0.1.zip)
2. Copia el zip **sin descomprimir** a la carpeta `mods` de Factorio.
3. Actívalo en el menú **Mods** y reinicia el juego.

También puedes copiar directamente la carpeta del mod (`Factory SVD 2.0/mod/factorysvd` o `Factory SVD 1.0.1/mod/factorysvd`) dentro de tu carpeta `mods`.

## Uso en el juego

- Abre el panel con el botón **SVD** de la barra superior o con **Ctrl + Mayús + F**.
- Pulsa **Actualizar datos** para recolectar la fábrica y lanzar el análisis.
- Revisa **Resumen** y **Diagnóstico** para saber qué está limitando la producción.
- Usa **Optimización** para pedir la producción máxima o la ampliación mínima hacia un objetivo.
- La pestaña **Avanzado** acepta un análisis generado por el motor Python.
- Los datos serán más detallados luego de que exista un historial sobre la partida

### Ajustes del mod

| Ajuste                    | Por defecto | Descripción                                                  |
| ------------------------- | ----------- | ------------------------------------------------------------ |
| `factorysvd-auto-minutes` | `5`         | Analiza automáticamente cada N minutos. `0` lo desactiva.    |
| `factorysvd-write-export` | `false`     | Escribe `export.json` en cada análisis para el motor Python. |
|                           |             |                                                              |

### Comandos

| Comando | Descripción |
| --- | --- |
| `/factorysvd` | Abre o cierra el panel. |
| `/factorysvd-export` | Exporta la fábrica a `script-output/factorysvd/export.json`. |
| `/factorysvd-testfactory` | Crea una fábrica de prueba junto al jugador. |

## Capturas del juego

Capturas de FactorySVD funcionando dentro de Factorio:

| | | |
| :---: | :---: | :---: |
| ![Captura del juego 1](screenshots/Screenshot%202026-11-29%20145603.jpg) | ![Captura del juego 2](screenshots/Screenshot%202026-11-29%20152117.jpg) | ![Captura del juego 3](screenshots/Screenshot%202026-11-29%20152136.jpg) |

## Cómo funciona

```mermaid
flowchart LR
    R["Recolección en el juego<br/>máquinas, cofres y estadísticas"] --> A["Matriz de producción A"]
    A --> S["SVD<br/>rango, núcleo y condicionamiento"]
    A --> L["Actividad real<br/>mínimos cuadrados acotados"]
    S --> D["Diagnóstico<br/>causa raíz y evidencia"]
    L --> D
    D --> O["Optimización<br/>LP y ampliación mínima"]
    O --> G["Panel SVD"]
    R -.->|export.json opcional| P["Motor Python<br/>análisis, gráficos y payload"]
    P -.->|pegar en Avanzado| G
```

Todo el camino principal ocurre dentro de Factorio. El motor Python es una vía opcional para análisis más profundos, experimentos y validación cruzada.

## La idea matemática

La fábrica se representa como una matriz **A**: cada fila es un ítem o fluido y cada columna un proceso (una receta con una productividad concreta). La casilla `A[i][j]` indica cuánto produce (positivo) o consume (negativo) el proceso `j` por unidad de velocidad de crafteo. Con las velocidades activas `x` y sus capacidades, el balance neto de la fábrica es `A·x`.

- **SVD (`A = UΣVᵀ`).** Valores singulares, rango, dependencias lineales, núcleo y condicionamiento. Responde a «¿cuántos procesos independientes tengo?» y «¿qué procesos son redundantes?».
- **Equilibrado de la matriz.** Se escala por flujo máximo y capacidad para que el condicionamiento sea comparable entre ítems y fluidos.
- **Actividad real.** Mínimos cuadrados con cotas (`0 ≤ x ≤ capacidad`) contra las tasas observadas de producción y consumo.
- **Optimización.** Programación lineal para maximizar producción o minimizar la ampliación necesaria, con dos etapas para evitar recomendaciones infladas.
- **Diagnóstico.** No sale del SVD: usa estados reales de las máquinas, ingredientes que faltan y logística de cofres para encontrar la causa raíz.

Los README de cada versión desarrollan la matemática y el funcionamiento con más detalle:

- [README de Factory SVD 2.0 (Factorio 2.1)](Factory%20SVD%202.0/README.md)
- [README de Factory SVD 1.0.1 (Factorio 1.1)](Factory%20SVD%201.0.1/README.md)

## Motor Python (opcional)

El motor reproduce los mismos análisis con NumPy/SciPy y añade experimentos con gráficos. Requiere **Python 3.10+** y las dependencias `numpy`, `scipy` y `matplotlib`.

```bash
cd "Factory SVD 2.0/engine"
python -m pip install numpy scipy matplotlib

# Análisis completo
python -m factorysvd analyze export.json

# Diagnóstico
python -m factorysvd diagnose export.json

# Optimización hacia un objetivo
python -m factorysvd optimize export.json --target iron-plate=1 --avail iron-ore=2

# Texto para pegar en la pestaña Avanzado
python -m factorysvd gui-payload export.json --out payload.txt

# Experimentos con SVD (PNG + CSV + results.md)
python -m factorysvd experiments --out experiments_out
```

`export.json` se obtiene con el ajuste `factorysvd-write-export` o con `/factorysvd-export`, y se guarda en `<datos de Factorio>/script-output/factorysvd/export.json`.

## Estructura del repositorio

```text
.
├── Factory SVD 1.0.1/                 # Versión para Factorio 1.1
│   ├── mod/factorysvd/                # Mod Lua (control, GUI, export, análisis)
│   ├── engine/                        # Motor Python (SVD, LP, diagnóstico)
│   ├── tools/                         # Verificador Lua y generadores de datos
│   └── README.md
├── Factory SVD 2.0/                   # Versión para Factorio 2.1
│   ├── mod/factorysvd/
│   ├── engine/
│   ├── tools/
│   └── README.md
├── screenshots/                       # Capturas del juego usadas en este README
├── factorysvd_1.0.1.zip               # Paquete listo para instalar en Factorio 1.1
└── factorysvd_2.0.0.zip               # Paquete listo para instalar en Factorio 2.1
```

Dentro de cada versión, el mod se divide en módulos con responsabilidades separadas:

| Archivo | Responsabilidad |
| --- | --- |
| `control.lua` | Eventos, trabajos incrementales y coordinación de fases. |
| `export.lua` | Recolección de máquinas, cofres y estadísticas. |
| `model.lua` | Construcción de la matriz de producción y clasificación de ítems. |
| `numeric.lua` | SVD, símplex y mínimos cuadrados en Lua. |
| `analysis.lua` | Análisis estructural y actividad observada. |
| `diagnose.lua` | Diagnóstico con causas raíz y evidencia. |
| `optimize.lua` | Formulación y resolución del problema lineal. |
| `engine.lua` | Motor incremental que encadena las fases. |
| `gui.lua` | Panel, pestañas y persistencia del formulario. |
| `testfactory.lua` | Fábrica de prueba para validar el flujo. |

## Desarrollo y pruebas

### Pruebas del motor Python

```bash
cd "Factory SVD 2.0/engine"
python -m unittest discover -s tests
```

La suite cubre el esquema de intercambio, la construcción de la matriz, el SVD, el diagnóstico, la optimización, los escenarios de referencia y el contrato de la GUI.

### Verificación estática de Lua

```bash
cd "Factory SVD 2.0"
python tools/lua_check.py mod/factorysvd/control.lua mod/factorysvd/gui.lua
```

El verificador comprueba equilibrio de bloques, uso de globales y compatibilidad con Lua 5.2. No sustituye a ejecutar el mod.

### Generar los paquetes

El zip debe contener la carpeta `factorysvd/` en la raíz, con `info.json` dentro. En Windows:

```powershell
Compress-Archive -Path "Factory SVD 2.0\mod\factorysvd" -DestinationPath factorysvd_2.0.0.zip -Force
Compress-Archive -Path "Factory SVD 1.0.1\mod\factorysvd" -DestinationPath factorysvd_1.0.1.zip -Force
```

En Linux/macOS, comprime la carpeta `mod/factorysvd` de forma que `info.json` quede en `factorysvd/info.json`.

## Limitaciones

- La foto de estados es instantánea: conviene confirmar los hallazgos con varios análisis.
- No se modelan cintas, robots en vuelo, tanques ni inventarios internos de máquinas.
- Sin estadísticas de fluidos, las recetas que solo producen o consumen fluidos quedan como procesos no identificables.
- La logística (distancias, buffers, transporte) no entra en la optimización.
- En bases muy grandes el análisis tarda más, aunque siempre se reparte en ticks.
- Pensado para un jugador que razona la fábrica; no es un planificador automático de despliegue.