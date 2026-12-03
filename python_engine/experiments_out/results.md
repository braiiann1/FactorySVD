# Experimentos FactorySVD

Datos: `real_export_factorio_1_1.json` — 62 ítems × 53 procesos.

### E1 · Aproximación de rango reducido (A equilibrada, rango 53)

| k | ‖A−A_k‖_F/‖A‖_F | ‖A−A_k‖₂/σ₁ | error balance (u=1) |
|---|---|---|---|
| 1 | 0.962 | 0.836 | 0.907 |
| 3 | 0.91 | 0.769 | 0.859 |
| 5 | 0.862 | 0.724 | 0.832 |
| 10 | 0.746 | 0.67 | 0.747 |
| 20 | 0.541 | 0.501 | 0.616 |
| 30 | 0.384 | 0.416 | 0.52 |
| 40 | 0.183 | 0.327 | 0.233 |
| 53 | 0 | 0 | 1.94e-15 |

Con k = 39 componentes se captura ≥ 95 % de la energía ‖A‖_F². Discrepancia máxima entre el error medido y el predicho por Eckart–Young: 5.0e-15 (≈ error de redondeo).
Lectura: el espectro decae lentamente (hacen falta ~3/4 de las componentes para el 95 %): esta fábrica NO es comprimible en pocas direcciones, porque cada receta aporta una columna casi independiente. Truncar pierde información de procesos concretos y no sirve para decidir qué máquina ampliar.

### E2 · Umbrales de truncamiento (pseudoinversa truncada, TSVD)

**A real equilibrada** (bien condicionada):

| rtol | k | error en x | residuo |
|---|---|---|---|
| 1e-14 | 53 | 0.00321 | 0.000346 |
| 1e-10 | 53 | 0.00321 | 0.000346 |
| 1e-08 | 53 | 0.00321 | 0.000346 |
| 1e-06 | 53 | 0.00321 | 0.000346 |
| 0.0001 | 53 | 0.00321 | 0.000346 |
| 0.01 | 52 | 0.174 | 0.00229 |
| 0.1 | 48 | 0.356 | 0.0217 |

**Con una ruta alternativa casi dependiente** (κ ≈ 1.31e+07):

| rtol | k | error en x | residuo |
|---|---|---|---|
| 1e-14 | 54 | 0.141 | 5.23e-07 |
| 1e-10 | 54 | 0.141 | 5.23e-07 |
| 1e-08 | 54 | 0.141 | 5.23e-07 |
| 1e-06 | 53 | 0.129 | 5.23e-07 |
| 0.0001 | 53 | 0.129 | 5.23e-07 |
| 0.01 | 52 | 0.216 | 0.00217 |
| 0.1 | 48 | 0.377 | 0.0207 |

Lectura: en la matriz real truncar no ayuda (el error solo empeora al pasarse del umbral). Con la casi-dependencia, el umbral adecuado (k=53 en vez de 54) mejora el error solo de forma modesta con este nivel de ruido (≈0,141 → 0,129); el efecto crece con el ruido. Lo más valioso aquí es que el SVD DETECTA la casi-dependencia (un σ ≈ 1e-7·σ₁ aislado), no que truncar sea decisivo.

### E3 · Efecto del condicionamiento (matrices 30×30 con κ controlado)

| κ₂ | error SVD | error ec. normales | error con δ=1e-10 | cota κ·δ |
|---|---|---|---|---|
| 1 | 9.55e-16 | 2.82e-16 | 9.2e-11 | 9.2e-11 |
| 100 | 6.35e-15 | 1.57e-13 | 1.36e-09 | 6.94e-09 |
| 1e+04 | 2.21e-13 | 4.13e-10 | 4.67e-08 | 7.15e-07 |
| 1e+06 | 1.23e-11 | 3.82e-06 | 5.5e-06 | 0.000108 |
| 1e+08 | 9.55e-10 | 0.019 | 0.00018 | 0.0124 |
| 1e+10 | 6.01e-08 | 3.25 | 0.0102 | 1.05 |
| 1e+12 | 7.89e-06 | 10.8 | 4.78 | 74.1 |

Lectura: el error del SVD crece como κ·ε; las ecuaciones normales como κ²·ε (casi toda la precisión se pierde entre κ≈1e8 y 1e10), y la sensibilidad a perturbaciones en los datos nunca supera κ·δ. Por eso el motor usa SVD y no forma AᵀA.

### E4 · Pseudoinversa vs mínimos cuadrados acotados (demanda = m × capacidad de placa de los ítems finales)

| m | residuo pinv | nº x<0 | nº x>cap | residuo acotado | x<0 | x>cap |
|---|---|---|---|---|---|---|
| 0.1 | 0.191 | 12 | 0 | 0.204 | 0 | 0 |
| 0.5 | 0.953 | 12 | 1 | 1.02 | 0 | 0 |
| 1 | 1.91 | 12 | 5 | 2.07 | 0 | 0 |
| 2 | 3.81 | 12 | 21 | 5.18 | 0 | 0 |
| 5 | 9.53 | 12 | 33 | 17.3 | 0 | 0 |

Lectura: la pseudoinversa minimiza el residuo sin restricciones y por eso puede dar actividades negativas o superiores a la capacidad (físicamente imposibles); lsq_linear con 0 ≤ x ≤ cap nunca viola las cotas, a cambio de un residuo mayor. Por eso la pseudoinversa solo se usa para análisis, no para recomendar.

### E5 · Rendimiento (matrices aleatorias dispersas tipo receta; tiempos en s, mejor de 1–3 ejecuciones)

| n | m | SVD completo | SVD reducido | pinv | lsq_linear | linprog |
|---|---|---|---|---|---|---|
| 25 | 31 | 8.692e-05 | 9.145e-05 | 3.817e-06 | 0.0001032 | 0.00112 |
| 50 | 62 | 0.0002728 | 0.0002422 | 8.566e-06 | 0.0002877 | 0.001171 |
| 100 | 125 | 0.001093 | 0.001005 | 5.432e-05 | 0.001005 | 0.001409 |
| 200 | 250 | 0.005154 | 0.004794 | 0.0003525 | 0.003768 | 0.001949 |
| 400 | 500 | 0.03434 | 0.02737 | 0.003349 | 0.01866 | 0.004427 |
| 600 | 750 | 0.1241 | 0.1164 | 0.00802 | 0.07546 | 0.006709 |

Exponente empírico del SVD completo (n ≥ 100): ≈ 2.63 (teórico 3). El análisis de hasta 600 procesos tarda ≈0,15 s; el coste de extraer los datos desde Lua (recorrer entidades) aún no se ha medido y es el riesgo de rendimiento previsible.
