# Murmur

*Local hold-to-dictate for macOS, powered by whisper.cpp.*

Dictée vocale pour Mac, qui tourne entièrement sur l'ordinateur : rien n'est envoyé sur Internet. Elle écrit dans n'importe quel champ de texte (Claude, Messages, Mail, Notes, le Terminal…).

## Installer

Ouvre l'app **Terminal**, colle cette ligne et appuie sur Entrée :

```bash
curl -fsSL https://raw.githubusercontent.com/jbmarchetti/murmur/main/install.sh | bash
```

Compte environ 5 minutes, surtout pour télécharger le modèle de transcription (550 Mo). Si Homebrew n'est pas encore installé, ton mot de passe Mac sera demandé une fois.

Ensuite, une seule fois :

1. **Réglages Système → Confidentialité et sécurité → Accessibilité** : active **Hammerspoon**. La fenêtre s'ouvre toute seule à la fin de l'installation.
2. À la première dictée, **autorise le micro** pour Hammerspoon.
3. Si macOS le propose, **autorise les notifications** de Hammerspoon. Elles servent à te prévenir quand une dictée est récupérée ou mise à jour.

## Utiliser

1. Clique dans le champ où tu veux écrire.
2. Appuie sur **⌘D** et **garde ⌘ enfoncé** pendant que tu parles. Tu peux lâcher D.
3. **Relâche ⌘** : le texte est collé puis envoyé.

Pendant que tu parles, une bulle au-dessus du champ affiche le texte en direct. **Échap** annule.

## Retrouver une dictée

L'icône **🎙** en haut de l'écran liste tes 15 dernières dictées : un clic copie le texte. Tout est aussi gardé dans le dossier `historique` : le texte pour toujours, l'audio 7 jours.

Si une transcription échoue ou traîne, elle continue en arrière-plan. Une notification t'avertit quand le texte est prêt dans le presse-papier : il suffit de faire ⌘V.

## Personnaliser

Dans le menu 🎙 :

- **Modifier mon vocabulaire…** : ajoute les noms propres et les mots que la dictée écorche. C'est pris en compte à la dictée suivante.
- **Modifier mes réglages…** : par exemple coller sans envoyer (`AUTO_SEND = false`) ou choisir un micro précis (`PREFERRED_MIC = "Jabra"`). La liste complète des réglages est en haut de `dictee.lua`. Après une modification, va dans le menu Hammerspoon et choisis **Reload Config**.

Ces deux fichiers t'appartiennent : les mises à jour n'y touchent jamais.

## Mises à jour

Elles s'installent toutes seules, entre deux dictées, et une notification te prévient. Pour forcer la vérification : menu 🎙 → **Mettre à jour maintenant**.

## En cas de souci

- **Rien ne se passe avec ⌘D** : vérifie que Hammerspoon est coché dans Accessibilité. Si c'est le cas mais que ça ne marche toujours pas, retire-le de la liste avec « − », relance Hammerspoon et coche-le de nouveau.
- **« Rien entendu »** : vérifie le micro choisi dans Réglages Système → Son → Entrée, et l'autorisation micro de Hammerspoon.
- **Autre problème** : relance la commande d'installation. Elle répare sans rien effacer.
