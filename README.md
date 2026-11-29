# Ma tasse (app iPhone pour tasses VSITOO S3 Pro et S6 Plus)

Application SwiftUI qui commande une tasse VSITOO en Bluetooth :
température en direct, batterie, lancer/arrêter, température cible (30 à 65 °C),
3 préréglages modifiables, Auto Sleep (2 h ou 4 h), infos de la tasse.

## Compilation
Le fichier `.github/workflows/build-ipa.yml` compile l'app sur GitHub (Mac virtuel) à chaque envoi de code.
Le résultat est un fichier `VsitooCup.ipa` à télécharger dans l'onglet **Actions**
(rubrique « Artifacts »). Il faut ensuite le signer et l'installer avec Sideloadly.

## Protocole Bluetooth (service A300)
- A301 : commandes (écriture sans réponse) ; A302 : notifications
- `03` demande l'état -> `03 01 [état] [temp] [batterie] [cible] 00 02 [autosleep h]`
- `04` demande les infos -> `04 01 [firmware x.y.z] [hardware x.y.z]`
- `02 XX` lance / règle à XX °C ; `02 00` arrête ; accusé `02 01`
- `08 HH` Auto Sleep en heures (2 ou 4) ; accusé `08 01`
