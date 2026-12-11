#!/usr/bin/env python3
"""Calcule les scores SUS des tests utilisateurs à partir de resultats.csv.

Une ligne par participant, les 10 réponses notées de 1 à 5. Score SUS :
questions impaires note − 1, paires 5 − note, somme × 2,5 (0 à 100).

Usage : python3 sus.py   (depuis n'importe quel dossier)
"""

import csv
import statistics
import sys
from pathlib import Path

CSV = Path(__file__).resolve().parent / "resultats.csv"


def sus_score(answers):
    return 2.5 * sum(a - 1 if i % 2 == 0 else 5 - a
                     for i, a in enumerate(answers))


def main():
    scores = []
    with CSV.open(newline="", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            try:
                answers = [int(row[f"sus{i}"]) for i in range(1, 11)]
            except (KeyError, ValueError):
                sys.exit(f"{row['participant']} : 10 notes de 1 à 5 attendues")
            if any(not 1 <= a <= 5 for a in answers):
                sys.exit(f"{row['participant']} : notes hors de 1 à 5")
            score = sus_score(answers)
            scores.append(score)
            print(f"{row['participant']}  {row['profil']:<22} {score:5.1f}")
    if scores:
        print(f"Moyenne ({len(scores)} participants)  "
              f"{statistics.mean(scores):5.2f}")


if __name__ == "__main__":
    main()
