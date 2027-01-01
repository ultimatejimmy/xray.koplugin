# À FAIRE

*Mis à jour le 1er janvier 2027. Le détail est dans [plan-implementation.md](plan-implementation.md) (plan général) et [plan-screens.md](plan-screens.md) (écrans et bibliothèque).*

## 1. Bugs notés pendant la lecture (à traiter avant lundi 4 janvier)

Pour chacun : **la page, le mot touché ou l'écran, ce qui s'affiche, ce qui était attendu.** L'heure aide aussi, pour retrouver le moment dans le journal du plugin.

-

## 2. Petites choses déjà repérées

- **Recherche des mots à souligner** : quand les fiches changent pendant qu'elle tourne (environ 39 s), son résultat est jeté et elle recommence 30 s plus tard. Vu deux fois le 1er janvier. Rien n'est perdu, mais c'est de la batterie gaspillée.
- **Une fiche lente par session** : environ 750 ms au lieu de 50 à 190. Cause inconnue.
- **« Revenir à une copie de la bibliothèque »** : essayé sur ordinateur, jamais sur la tablette.
- **Fiches qui mélangent deux personnes de même nom** : une mère et sa fille, et un surnom qui appartient à un oncle. À séparer avec l'accord du lecteur.
- **Liens rompus** : les prochains scans les notent. Restent à réparer les chapitres déjà scannés.
- **Naissance sur le site** : pour les chapitres déjà scannés, le site ne la montre qu'à la fin du chapitre.
- **Alias sur le site** : la tablette envoie maintenant l'endroit où chaque nom apparaît (`names_met`). La partie du site est écrite, pas encore en service.
- **Tome 3** : son répertoire biographique avait été scanné comme un chapitre. Vérifier ce qu'il a laissé.
- **Alias « Test Migration »** sur la fiche de Robert de Gamaches : reste d'un essai fait depuis le site, déjà refusé. Vérifier qu'il ne s'affiche plus.
- **Traductions** : `tools/check_translations.py` signale 17 textes absents de `en.po`.

## 3. La refonte, après

Dans l'ordre conseillé. Rien ne presse : le plugin marche sans.

| | Quoi | Taille | Avant de commencer |
|---|---|---|---|
| **1** | **Réponses de l'IA complétées** (étape 9 du plan général) : dire si un mot est un nom ou un titre, le mot pour les deux côtés d'un lien. Les listes de titres par langue disparaissent | Grande | Quelques chapitres scannés de plus. Accord du lecteur sur le coût des essais |
| **2** | **Les scans écrivent directement dans la bibliothèque** (écrans, étape 6). Même code que le point 1, donc ensemble | Grande | Point 1 |
| **3** | **Les corrections passent par `xray_writer.lua`** (écrans, étape 5). Il est prêt et d'accord avec le site ; il manque l'annulation | Grande | |
| **4** | **L'arbre fait à la page du lecteur** (écrans, étape 7), comme sur le site | Moyenne | |
| **5** | **Listes et chronologie lues dans la bibliothèque** (écrans, étape 4) | Moyenne | |
| **6** | **Retirer les anciennes fiches** (écrans, étape 8) : jusqu'à environ 1 450 lignes de moins | Moyenne | Points 2 à 5 |

Ce que les points 2 à 6 apportent : surtout un code plus propre. En mémoire, environ 2 Mo sur les 160 de KOReader.

## 4. Nouveautés prévues

- **Recueils de nouvelles** (étape 8) : chaque histoire avec ses personnages et sa progression. Il faut un recueil sur la tablette.
- **Groupes** sur les fiches et sur l'arbre (étape 12).
- **Écran des petits conflits** entre la tablette et le site.
- **Lecteurs du plugin d'origine** : reprise de leurs fichiers, nom du plugin, versions à publier (étape 15).

# EN COURS

# FAIT

- **Ce que l'IA sait de l'Histoire** (1er janvier) : une seule règle dans les consignes, pour tous les champs. Au scan, le plugin écarte les alias absents du chapitre, les morts qu'il ne raconte pas et les phrases avec une année à venir (`xray_hindsight.lua`). À relire sur le prochain chapitre scanné.
- **Alias connus par l'Histoire seulement** (1er janvier) : une fiche ne montre un autre nom que si le livre l'a déjà employé, à la page du lecteur ou avant.
- **Morts annoncées trop tôt** (1er janvier) : l'IA donnait la date connue par l'Histoire. Elle ne s'affiche plus tant que l'histoire n'a pas raconté la mort.
- Une seule bibliothèque SQLite, partagée avec le site dans les deux sens.
- Toutes les fiches et la petite fenêtre lisent la bibliothèque.
- Retour à une copie de la bibliothèque.
