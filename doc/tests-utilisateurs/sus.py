#!/usr/bin/env python3
"""Calcule les résultats des tests utilisateurs à partir de resultats.csv.

Écrit doc/overleaf/tests-utilisateurs.tex, lu par le rapport et la
présentation : tableau des tâches, tableau des scores SUS, résumé de diapo.
Les lignes sans résultat de tâche sont ignorées : on peut tester moins de
cinq personnes. Sans aucune ligne remplie, le fichier garde les champs
« À compléter ».

Usage : python3 sus.py   (depuis n'importe quel dossier)
"""

import csv
import statistics
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
CSV = HERE / "resultats.csv"
OUT = HERE.parent / "overleaf" / "tests-utilisateurs.tex"

TASKS = [
    "1. Partie Normale",
    "2. Créer un compte",
    "3. Meilleur coup en replay",
    "4. Face à face",
    "5. Anglais",
]
OUTCOMES = {"R", "A", "E"}

HEADER = r"""% Généré par doc/tests-utilisateurs/sus.py à partir de resultats.csv :
% ne pas modifier à la main.
\providecommand{\acompleter}[1]{{\color{orange!75!black}\itshape [À compléter : #1]}}
"""


def fail(message):
    sys.exit(f"resultats.csv : {message}")


def tex(text):
    for a, b in [("\\", r"\textbackslash{}"), ("&", r"\&"), ("%", r"\%"),
                 ("_", r"\_"), ("#", r"\#"), ("$", r"\$"), ("{", r"\{"),
                 ("}", r"\}")]:
        text = text.replace(a, b)
    return text


def sus_score(answers):
    # Questions impaires (positives) : note − 1 ; paires : 5 − note.
    total = sum(a - 1 if i % 2 == 0 else 5 - a for i, a in enumerate(answers))
    return total * 2.5


def grade(score):
    # Échelle d'adjectifs de Bangor, Kortum et Miller (2009).
    if score >= 80.3:
        return "excellent"
    if score >= 68:
        return "bon"
    if score >= 51:
        return "passable"
    return "insuffisant"


def duration(seconds):
    seconds = round(seconds)
    if seconds < 60:
        return f"{seconds}~s"
    return f"{seconds // 60}~min~{seconds % 60:02d}"


def decimal(value):
    return f"{value:.1f}".replace(".", ",")


def read_rows():
    rows = []
    with CSV.open(newline="", encoding="utf-8") as f:
        for line, row in enumerate(csv.DictReader(f), start=2):
            row = {k: (v or "").strip() for k, v in row.items()}
            if not row["t1"]:
                continue
            p = row["participant"] or f"ligne {line}"
            tasks = []
            for i in range(1, 6):
                outcome = row[f"t{i}"].upper()
                if outcome not in OUTCOMES:
                    fail(f"{p}, t{i} : R, A ou E attendu, pas « {outcome} »")
                time = row[f"t{i}_temps"]
                if outcome != "E" and not time.isdigit():
                    fail(f"{p}, t{i}_temps : durée en secondes attendue")
                tasks.append((outcome, int(time) if time.isdigit() else None))
            answers = []
            for i in range(1, 11):
                value = row[f"sus{i}"]
                if value not in {"1", "2", "3", "4", "5"}:
                    fail(f"{p}, sus{i} : note de 1 à 5 attendue")
                answers.append(int(value))
            rows.append({"id": p, "profil": row["profil"], "tasks": tasks,
                         "sus": sus_score(answers)})
    return rows


def placeholders():
    lines = "\n".join(
        rf"{t} & \acompleter{{x/5}} & & & \\" for t in TASKS)
    return HEADER + r"""\newcommand{\utNombre}{\acompleter{nombre}}
\newcommand{\utSusMoyen}{\acompleter{score}}
\newcommand{\utTableauTaches}{%
\begin{tabular}{@{}lcccc@{}}
\toprule
Tâche & Réussie seul & Avec aide & Échec & Temps médian \\
\midrule
""" + lines + r"""
\bottomrule
\end{tabular}}
\newcommand{\utTableauSus}{\acompleter{scores SUS par participant}}
\newcommand{\utResumeDiapo}{\acompleter{réussite, SUS moyen}}
"""


def results(rows):
    n = len(rows)
    task_lines = []
    alone_total = 0
    for i, name in enumerate(TASKS):
        outcomes = [r["tasks"][i] for r in rows]
        alone = sum(o == "R" for o, _ in outcomes)
        helped = sum(o == "A" for o, _ in outcomes)
        failed = sum(o == "E" for o, _ in outcomes)
        alone_total += alone
        times = [t for o, t in outcomes if o != "E"]
        median = duration(statistics.median(times)) if times else "---"
        task_lines.append(
            rf"{name} & {alone}/{n} & {helped}/{n} & {failed}/{n} & {median} \\")

    scores = [r["sus"] for r in rows]
    mean = statistics.mean(scores)
    sus_lines = [rf"{r['id']} & {tex(r['profil'])} & {decimal(r['sus'])} \\"
                 for r in rows]
    rate = round(100 * alone_total / (5 * n))

    return HEADER + rf"""\newcommand{{\utNombre}}{{{n}}}
\newcommand{{\utSusMoyen}}{{{decimal(mean)}}}
\newcommand{{\utTableauTaches}}{{%
\begin{{tabular}}{{@{{}}lcccc@{{}}}}
\toprule
Tâche & Réussie seul & Avec aide & Échec & Temps médian \\
\midrule
""" + "\n".join(task_lines) + rf"""
\bottomrule
\end{{tabular}}}}
\newcommand{{\utTableauSus}}{{%
\begin{{tabular}}{{@{{}}llr@{{}}}}
\toprule
Participant & Profil & SUS \\
\midrule
""" + "\n".join(sus_lines) + rf"""
\midrule
\textbf{{Moyenne}} & écart type {decimal(statistics.pstdev(scores))} & \textbf{{{decimal(mean)}}} \\
\bottomrule
\end{{tabular}}}}
\newcommand{{\utResumeDiapo}}{{{rate}\,\% des tâches réussies seul ;
  SUS moyen \textbf{{{decimal(mean)}}}/100 ({grade(mean)})}}
"""


def main():
    rows = read_rows()
    OUT.write_text(results(rows) if rows else placeholders(), encoding="utf-8")
    if rows:
        mean = statistics.mean(r["sus"] for r in rows)
        print(f"{len(rows)} participant(s), SUS moyen {mean:.1f} "
              f"({grade(mean)}) → {OUT}")
    else:
        print(f"Aucun résultat saisi : champs « À compléter » → {OUT}")


if __name__ == "__main__":
    main()
