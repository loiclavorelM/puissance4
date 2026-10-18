# Tests utilisateurs

Kit pour tester l'application avec cinq personnes qui ne la connaissent pas
(protocole du rapport, section « Tests utilisateurs »).

1. Imprimer `kit.pdf` (compiler `kit.tex` dans Overleaf ou avec pdfLaTeX) :
   guide de l'observateur, cartes de tâches à découper, puis pour chaque
   participant une fiche d'observation et un questionnaire SUS.
2. Faire passer les tests en suivant le guide (environ 15 minutes chacun).
3. Saisir une ligne par participant dans `resultats.csv` :
   - `profil` : quelques mots, par exemple `24 ans, joue souvent` ;
   - `t1` à `t5` : `R` (réussie seul), `A` (avec aide) ou `E` (échec) ;
   - `t1_temps` à `t5_temps` : durée en secondes (vide si échec) ;
   - `sus1` à `sus10` : les notes cochées, de 1 à 5.

   Les lignes vides sont ignorées : on peut tester moins de cinq personnes.
4. `python3 sus.py` : calcule les scores SUS et réécrit
   `doc/overleaf/tests-utilisateurs.tex`, lu par le rapport (tableaux) et la
   présentation (résumé). Recompiler, puis écrire les observations dans le
   rapport, à la place du champ « À compléter ».
