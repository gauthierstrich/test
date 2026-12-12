#!/usr/bin/env python3
"""
QCM Helper GUI — Lance l'application macOS native en Swift (Liquid Glass + fond transparent).
"""

import argparse
import os
import shutil
import subprocess
import sys


def ensure_swift_binary(base_dir: str) -> str:
    """Compile QcmApp.swift en binaire natif si nécessaire et retourne son chemin."""
    swift_src = os.path.join(base_dir, "QcmApp.swift")
    binary_path = os.path.join(base_dir, "qcm_app")

    need_compile = not os.path.exists(binary_path)
    if not need_compile and os.path.exists(swift_src):
        if os.path.getmtime(swift_src) > os.path.getmtime(binary_path):
            need_compile = True

    if need_compile:
        if not shutil.which("swiftc"):
            raise RuntimeError("'swiftc' est introuvable (Xcode Command Line Tools requis).")
        subprocess.run(
            ["swiftc", "-O", swift_src, "-o", binary_path],
            check=True,
            cwd=base_dir,
        )

    return binary_path


def run_gui(model: str = "gemini-4-hydrogen", effort: str = "low", interval: float = 0.5) -> int:
    """Lance l'application Swift minimaliste Liquid Glass."""
    del interval
    if not shutil.which("agy"):
        print("Erreur : 'agy' n'est pas installé ou introuvable dans le PATH.", file=sys.stderr)
        return 1

    base_dir = os.path.dirname(os.path.abspath(__file__))
    try:
        binary = ensure_swift_binary(base_dir)
    except Exception as e:
        print(f"Erreur de compilation Swift : {e}", file=sys.stderr)
        return 1

    try:
        proc = subprocess.run(
            [binary, "--model", model, "--effort", effort],
            cwd=base_dir,
        )
        return proc.returncode
    except KeyboardInterrupt:
        return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Interface graphique native Swift (Liquid Glass) pour QCM Helper."
    )
    parser.add_argument(
        "--model",
        type=str,
        default="gemini-4-hydrogen",
        help="Modèle à utiliser avec agy (défaut: gemini-4-hydrogen).",
    )
    parser.add_argument(
        "--effort",
        type=str,
        default="low",
        choices=["low", "medium", "high", "xhigh", "max"],
        help="Niveau de raisonnement pour agy (défaut: low).",
    )
    args = parser.parse_args()
    return run_gui(model=args.model, effort=args.effort)


if __name__ == "__main__":
    sys.exit(main())
