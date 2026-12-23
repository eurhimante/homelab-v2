# Horizon sur le réseau privé

Depuis WSL, avec Docker Compose v2 récent, Git, curl, flock et OpenSSL, lancer depuis la racine du homelab

```bash
bash scripts/horizon.sh install
```

Le dépôt ~/dev/horizon doit être propre sur 197b300 (FIN-09A), avec horizon-dev actif et sa base à la révision 0014_household. Le script extrait le code suivi, construit les images et demande un mot de passe local pour le compte horizon. Il arrête les écritures, sauvegarde la base dans backups/horizon, restaure dans un volume dédié et reprend les workers actifs. Garder data/horizon et backups/horizon privés et hors Git. Ne pas relancer la pile de développement sur ces mêmes synchronisations.

## Nginx Proxy Manager

1. Vérifier que le LAN est 192.168.1.0/24. Sinon adapter nginx.conf et l'adresse de test de scripts/horizon.sh avant installation.
2. Choisir un nom DNS local sous un domaine contrôlé et le faire pointer sur la même IP LAN que les autres hôtes NPM. Préparer un certificat reconnu pour ce nom (DNS-01 ou autorité privée). Ne créer aucune redirection Internet.
3. Créer une Access List avec Allow 192.168.1.0/24 puis Deny all. Désactiver Satisfy Any, activer Pass Auth to Host et laisser Authorization vide. Le mot de passe est vérifié dans le conteneur web Horizon, pour toutes les routes.
4. Créer le Proxy Host avec cette liste dès le départ. Utiliser http vers 127.0.0.1 port 8083, cache désactivé, certificat et Force SSL. Conserver les en-têtes X-Real-IP et X-Forwarded-Proto définis par NPM. NPM doit voir les véritables IP des clients. Si un relais masque les IP, corriger le routage avant utilisation.
5. Depuis un autre appareil du LAN en navigation privée, vérifier la demande de mot de passe et ouvrir /api/health après connexion. Hors LAN, vérifier que le site reste inaccessible. Si nécessaire ajouter le lien HTTPS à Homepage dans sa configuration locale.

## Exploitation

Utiliser bash scripts/horizon.sh avec status pour contrôler, password pour changer le mot de passe ou start pour reprendre après arrêt. Le profil horizon est indépendant du démarrage par défaut. Ne pas lancer tous les profils sans la préparation des volumes.

En cas d'erreur pendant la bascule, le script tente de relancer horizon-dev. Une cible non vide bloque toute nouvelle copie. Conserver le dump et examiner la cible avant toute intervention. La commande rollback arrête les services Horizon du homelab et relance les anciens conteneurs. Les nouvelles écritures restent sur le volume du homelab et ne sont pas recopiées dans la base de développement. Sauvegarder la nouvelle base avant tout retour arrière après utilisation.
