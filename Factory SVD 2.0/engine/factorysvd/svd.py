"""Análisis SVD de la matriz de producción: A = U Σ Vᵀ.

Todo se calcula a partir de una única descomposición (np.linalg.svd, LAPACK gesdd),
que es numéricamente estable; no se forman nunca AᵀA ni inversas explícitas.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np


@dataclass(frozen=True)
class SVDResult:
    U: np.ndarray    # (m, m)
    S: np.ndarray    # (min(m,n),) descendente
    Vt: np.ndarray   # (n, n)
    shape: tuple[int, int]
    tol: float       # umbral numérico: σ ≤ tol se considera 0
    rank: int

    @property
    def cond_effective(self) -> float:
        """σ₁/σ_r: condicionamiento de A restringida a su rango numérico."""
        return float(self.S[0] / self.S[self.rank - 1]) if self.rank > 0 else float("inf")

    @property
    def cond_2(self) -> float:
        """κ₂(A) = σ₁/σ_min; infinito si A es numéricamente singular/deficiente en rango."""
        smin = self.S[-1]
        return float("inf") if self.rank < len(self.S) or smin == 0 else float(self.S[0] / smin)

    @property
    def is_rank_deficient(self) -> bool:
        return self.rank < min(self.shape)


def default_tol(S: np.ndarray, shape: tuple[int, int], rtol: float | None = None) -> float:
    """Umbral estándar max(m,n)·ε·σ₁ (el mismo criterio que np.linalg.matrix_rank)."""
    if S.size == 0:
        return 0.0
    rtol = max(shape) * np.finfo(float).eps if rtol is None else rtol
    return float(rtol * S[0])


def svd_analysis(A: np.ndarray, rtol: float | None = None) -> SVDResult:
    A = np.asarray(A, dtype=float)
    if A.ndim != 2 or A.size == 0:
        raise ValueError("A debe ser una matriz 2D no vacía")
    if not np.all(np.isfinite(A)):
        raise ValueError("A contiene valores no finitos")
    U, S, Vt = np.linalg.svd(A, full_matrices=True)
    tol = default_tol(S, A.shape, rtol)
    return SVDResult(U, S, Vt, A.shape, tol, int(np.sum(S > tol)))


def null_space(res: SVDResult) -> np.ndarray:
    """Base ortonormal de ker(A) (n × (n−r)): combinaciones de procesos sin efecto neto."""
    return res.Vt[res.rank:].T


def left_null_space(res: SVDResult) -> np.ndarray:
    """Base ortonormal de ker(Aᵀ) (m × (m−r)): combinaciones de ítems cuyo balance es siempre 0."""
    return res.U[:, res.rank:]


def pinv(res: SVDResult, k: int | None = None) -> np.ndarray:
    """Pseudoinversa A⁺ = V_k Σ_k⁻¹ U_kᵀ usando las k primeras componentes (por defecto, el rango)."""
    k = res.rank if k is None else k
    if not 0 <= k <= len(res.S):
        raise ValueError("k fuera de rango")
    if k == 0:
        return np.zeros((res.shape[1], res.shape[0]))
    return (res.Vt[:k].T / res.S[:k]) @ res.U[:, :k].T


def low_rank(res: SVDResult, k: int) -> np.ndarray:
    """Mejor aproximación de rango k (Eckart–Young) en norma 2 y de Frobenius."""
    if not 0 <= k <= len(res.S):
        raise ValueError("k fuera de rango")
    return (res.U[:, :k] * res.S[:k]) @ res.Vt[:k]


def low_rank_error(res: SVDResult, k: int) -> tuple[float, float]:
    """(‖A−A_k‖₂, ‖A−A_k‖_F) calculados exactamente desde los valores singulares."""
    tail = res.S[k:]
    return (float(tail[0]) if tail.size else 0.0, float(np.sqrt(np.sum(tail ** 2))))


def energy_fraction(res: SVDResult) -> np.ndarray:
    """Fracción acumulada de ‖A‖_F² capturada por las k primeras componentes."""
    e = res.S ** 2
    total = e.sum()
    return np.cumsum(e) / total if total > 0 else np.zeros_like(e)


def solve_min_norm(res: SVDResult, b: np.ndarray, k: int | None = None) -> np.ndarray:
    """Solución de mínima norma de min ‖Ax−b‖₂ vía pseudoinversa truncada.

    OJO: no impone x ≥ 0 ni cotas de capacidad; puede ser físicamente inviable.
    La versión restringida llega en la Fase 5 (optimize.py).
    """
    return pinv(res, k) @ np.asarray(b, dtype=float)
