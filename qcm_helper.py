#!/usr/bin/env python3
"""
QCM Helper CLI — Surveille le presse-papier macOS et envoie les QCM à l'agent Antigravity via `agy`.
"""

import argparse
import json
import os
import shutil
import subprocess
import sys
import time

# Couleurs ANSI pour le terminal
CYAN = "\033[96m"
GREEN = "\033[92m"
YELLOW = "\033[93m"
RED = "\033[91m"
DIM = "\033[2m"
BOLD = "\033[1m"
RESET = "\033[0m"


def get_clipboard() -> str:
    """Lit le contenu texte actuel du presse-papier macOS via pbpaste."""
    try:
        result = subprocess.run(
            ["pbpaste"],
            capture_output=True,
            text=True,
            timeout=2,
        )
        return result.stdout
    except Exception:
        return ""


def build_prompt(qcm_text: str, explain: bool = False) -> str:
    """Construit le prompt envoyé à agy pour obtenir la ou les réponses du QCM."""
    instruction = (
        "Tu es un assistant spécialisé dans la résolution de QCM.\n"
        "Le texte ci-dessous peut contenir UNE ou PLUSIEURS questions, avec ou sans numérotation, "
        "et les propositions peuvent avoir des lettres/chiffres (a, b, c, 1, 2...) OU AUCUN préfixe.\n\n"
        "Règles strictes :\n"
        "1. Détecte chaque question et ses propositions associées.\n"
        "2. Pour chaque bonne réponse :\n"
        "   - Si un chiffre ou une lettre figure devant la proposition choisie (ex: 'a)', 'B.', '1.', '2)'), "
        "renvoie UNIQUEMENT cette lettre ou ce chiffre (ex: 'b' ou '2'), sans le texte qui suit. "
        "(Si plusieurs réponses sont bonnes pour une question, sépare-les par ', '.)\n"
        "   - S'il n'y a RIEN (ni lettre ni chiffre) devant les propositions, renvoie la phrase entière "
        "de la bonne réponse.\n"
        "3. Format de sortie :\n"
        "   - S'il y a une seule question : renvoie uniquement la réponse.\n"
        "   - S'il y a plusieurs questions : renvoie une ligne par question sous la forme :\n"
        "     Q1 : <réponse>\n"
        "     Q2 : <réponse>\n"
    )
    if explain:
        instruction += "4. Ajoute une explication très brève (1 phrase max) après chaque réponse."
    else:
        instruction += (
            "4. N'affiche AUCUNE réflexion, AUCUNE explication, AUCUNE phrase d'introduction ou de conclusion. "
            "Uniquement la ou les réponses."
        )

    return f"{instruction}\n\n---\n{qcm_text}\n---"


def build_image_prompt(image_path: str, explain: bool = False) -> str:
    """Construit le prompt envoyé à agy pour analyser une capture d'écran de QCM."""
    instruction = (
        f"Lis et analyse la capture d'écran située à : {image_path}\n\n"
        "Tu es un assistant spécialisé dans la résolution de QCM.\n"
        "La capture peut contenir UNE ou PLUSIEURS questions, avec ou sans numérotation, "
        "et les propositions peuvent avoir des lettres/chiffres (a, b, c, 1, 2...) OU AUCUN préfixe.\n\n"
        "Règles strictes :\n"
        "1. NE RÉPONDS QU'AUX QUESTIONS dont l'intégralité de l'énoncé ET l'intégralité des propositions "
        "sont complètement visibles à l'écran. Ignore totalement toute question ou proposition coupée.\n"
        "2. Pour chaque bonne réponse :\n"
        "   - Si un chiffre ou une lettre figure devant la proposition choisie (ex: 'a)', 'B.', '1.', '2)'), "
        "renvoie UNIQUEMENT cette lettre ou ce chiffre (ex: 'b' ou '2'), sans le texte qui suit. "
        "(Si plusieurs réponses sont bonnes pour une question, sépare-les par ', '.)\n"
        "   - S'il n'y a RIEN (ni lettre ni chiffre) devant les propositions, renvoie la phrase entière "
        "de la bonne réponse.\n"
        "3. Format de sortie :\n"
        "   - S'il y a une seule question complète : renvoie uniquement la réponse.\n"
        "   - S'il y a plusieurs questions complètes : renvoie une ligne par question sous la forme :\n"
        "     Q1 : <réponse>\n"
        "     Q2 : <réponse>\n"
    )
    if explain:
        instruction += "4. Ajoute une explication très brève (1 phrase max) après chaque réponse."
    else:
        instruction += (
            "4. N'affiche AUCUNE réflexion, AUCUNE explication, AUCUNE phrase d'introduction ou de conclusion. "
            "Uniquement la ou les réponses."
        )

    return instruction


def ask_agy(prompt: str, model: str = "gemini-4-hydrogen", effort: str = "low") -> tuple[bool, str]:
    """Appelle le CLI `agy` en mode non-interactif (-p) et retourne (succès, réponse)."""
    cmd = [
        "agy",
        "-p",
        prompt,
        "--disable-slash-commands",
        "--model",
        model,
        "--effort",
        effort,
        "--output-format",
        "json",
    ]

    try:
        result = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=120,
            cwd=os.path.dirname(os.path.abspath(__file__)),
        )
        if result.returncode != 0:
            err = result.stderr.strip() or result.stdout.strip() or f"Code erreur {result.returncode}"
            return False, err

        raw = result.stdout.strip()
        try:
            payload = json.loads(raw)
            if payload.get("status") not in (None, "SUCCESS"):
                return False, payload.get("error") or f"Statut agy : {payload.get('status')}"
            response_text = (payload.get("response") or "").strip()
            return True, response_text
        except json.JSONDecodeError:
            return True, raw
    except subprocess.TimeoutExpired:
        return False, "Délai d'attente dépassé (120s) lors de l'appel à agy."
    except FileNotFoundError:
        return False, "La commande 'agy' est introuvable dans le PATH."
    except Exception as e:
        return False, str(e)


def print_header() -> None:
    print(f"{BOLD}{CYAN}=== QCM Helper (via agy) ==={RESET}")
    print(f"{DIM}Copiez un QCM (Cmd+C) pour obtenir la réponse automatiquement.{RESET}")
    print(f"{DIM}Appuyez sur Ctrl+C pour quitter.{RESET}\n")


def process_qcm(text: str, model: str, effort: str, explain: bool) -> None:
    preview = " ".join(text.strip().split())
    if len(preview) > 90:
        preview = preview[:87] + "..."

    print(f"{YELLOW}📋 Nouveau QCM détecté :{RESET} {DIM}{preview}{RESET}")
    print(f"{DIM}⏳ Analyse en cours via agy ({model}, {effort})...{RESET}")

    prompt = build_prompt(text, explain=explain)
    ok, response = ask_agy(prompt, model=model, effort=effort)

    if ok:
        print(f"\n{BOLD}{GREEN}✅ Réponse :{RESET}")
        print(response)
    else:
        print(f"\n{BOLD}{RED}❌ Erreur :{RESET} {response}")

    print(f"\n{DIM}{'-' * 50}{RESET}\n")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Surveille le presse-papier et résout les QCM via Antigravity (agy)."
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
    parser.add_argument(
        "--interval",
        type=float,
        default=0.5,
        help="Intervalle de vérification du presse-papier en secondes (défaut: 0.5).",
    )
    parser.add_argument(
        "--once",
        action="store_true",
        help="Analyse le contenu actuel du presse-papier une seule fois et quitte.",
    )
    parser.add_argument(
        "--explain",
        action="store_true",
        help="Demande une brève explication en plus de la réponse.",
    )
    parser.add_argument(
        "--gui",
        action="store_true",
        help="Lance l'interface graphique minimaliste.",
    )
    args = parser.parse_args()

    if not shutil.which("agy"):
        print(f"{RED}Erreur : 'agy' n'est pas installé ou introuvable dans le PATH.{RESET}", file=sys.stderr)
        return 1

    if not shutil.which("pbpaste"):
        print(f"{RED}Erreur : 'pbpaste' est requis (macOS uniquement).{RESET}", file=sys.stderr)
        return 1

    if args.gui:
        from qcm_gui import run_gui

        return run_gui(model=args.model, effort=args.effort, interval=args.interval)

    if args.once:
        current = get_clipboard().strip()
        if not current:
            print(f"{YELLOW}Le presse-papier est vide.{RESET}")
            return 0
        process_qcm(current, model=args.model, effort=args.effort, explain=args.explain)
        return 0

    print_header()
    last_text = get_clipboard().strip()

    try:
        while True:
            time.sleep(args.interval)
            current = get_clipboard().strip()
            if current and current != last_text:
                last_text = current
                process_qcm(current, model=args.model, effort=args.effort, explain=args.explain)
    except KeyboardInterrupt:
        print(f"\n{DIM}Arrêt de QCM Helper. À bientôt !{RESET}")
        return 0


if __name__ == "__main__":
    sys.exit(main())
