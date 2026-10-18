# Rapport et présentation (Overleaf)

Projet LaTeX à importer dans Overleaf : *New Project → Upload Project*, puis
le zip de ce dossier.

- `rapport.tex` : rapport de projet et manuel d'utilisateur (document
  principal, classe `report`).
- `presentation.tex` : présentation de soutenance (Beamer, 16:9). Pour la
  compiler dans Overleaf : *Menu → Main document → presentation.tex*.
- `cahier-des-charges-court.tex` : le cahier des charges (version courte).
  Son PDF compilé, `cahier-des-charges-court.pdf`, est inclus en annexe du
  rapport : il doit rester dans le projet.
- `figures/` : maquettes et captures de l'application.

Compilateur : pdfLaTeX (celui par défaut d'Overleaf).

Les passages en orange marqués *[À compléter : …]* attendent des données que
seul l'auteur peut fournir : observations des tests utilisateurs, autres
sources consultées. Les résultats chiffrés des tests utilisateurs viennent
de `doc/tests-utilisateurs/` (`python3 sus.py` régénère
`tests-utilisateurs.tex`).
