"""Equilibrado de A: unidades físicas muy distintas (fluidos a 100 ud/s, módulos a 0,1 ud/s)
hacen que σ₁/σ_r dependa de las unidades. Se normaliza de forma físicamente interpretable:

    A_s = D⁻¹ · A · diag(cap),   D = diag(r),   r_i = max_j |A_ij|·cap_j  (flujo máximo del ítem i)

  * columnas: la variable pasa a ser la utilización u_j = x_j / cap_j ∈ [0, 1]
  * filas:    cada ítem se mide como fracción de su flujo máximo (|A_s| ≤ 1, máx. por fila = 1)
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np

from .matrices import FactoryModel


@dataclass(frozen=True)
class Scaled:
    As: np.ndarray
    row_scale: np.ndarray   # r (m,)
    col_scale: np.ndarray   # cap (n,)

    def x_from_u(self, u: np.ndarray) -> np.ndarray:
        return np.asarray(u) * self.col_scale

    def u_from_x(self, x: np.ndarray) -> np.ndarray:
        return np.asarray(x) / self.col_scale


def equilibrate(model: FactoryModel) -> Scaled:
    cap = np.where(model.capacity > 0, model.capacity, 1.0)
    full = model.A * cap                          # flujo de cada proceso a plena utilización
    r = np.max(np.abs(full), axis=1)
    r = np.where(r > 0, r, 1.0)
    return Scaled(full / r[:, None], r, cap)
