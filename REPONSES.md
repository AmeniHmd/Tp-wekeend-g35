# TP week-end G35 – Wiki interne en GitOps

**Amani HMIDI**

## 1. Réponses aux questions

### 1. Pourquoi PostgreSQL est-il un StatefulSet et Wiki.js un Deployment ?

PostgreSQL a besoin de conserver ses données même si son Pod est supprimé ou redémarré. Le StatefulSet permet de garder un nom stable pour le Pod (`wiki-prod-postgresql-0`) et de lui associer un volume persistant grâce à `volumeClaimTemplates`.

Wiki.js, de son côté, stocke ses données dans PostgreSQL. Ses Pods peuvent donc être remplacés ou répliqués plus facilement avec un Deployment. Dans ce TP, j'utilise un réplica en staging et deux en production avec le mode HA activé. PostgreSQL reste à un seul réplica.

### 2. À quoi servent les vagues de synchronisation ici ? Que se passerait-il sans elles ?

Les vagues de synchronisation permettent de définir l'ordre dans lequel Argo CD déploie les ressources.

- Vague 0 : PostgreSQL et la ConfigMap.
- Vague 1 : Wiki.js, son Service, son Ingress et les ressources de sauvegarde en production.
- PostSync : exécution du Job qui vérifie que `/healthz` répond, une fois la synchronisation réussie et les ressources en bonne santé.

Sans les vagues, Wiki.js pourrait démarrer avant que PostgreSQL soit disponible. L'init container permettrait quand même d'attendre la base grâce à `pg_isready`, mais l'ordre de déploiement serait moins bien maîtrisé.

### 3. Pourquoi la prod est-elle en synchronisation manuelle ? Donner un argument pour activer selfHeal en prod et un contre.

La production est utilisée par les utilisateurs. Je préfère donc vérifier les modifications dans Argo CD avant de les appliquer, pour éviter de déployer automatiquement une mauvaise configuration ou une version non testée.

L'avantage de `selfHeal` est qu'il permet de corriger automatiquement les modifications manuelles et de revenir à l'état défini dans Git. Son inconvénient est qu'il pourrait annuler une correction temporaire réalisée pendant un incident.

Dans notre configuration, le staging utilise la synchronisation automatique avec `prune` et `selfHeal`. La production reste en synchronisation manuelle. Pour utiliser `selfHeal`, il faudrait activer la synchronisation automatique en production.

### 4. Quelle est la différence entre le rollback de la console Argo CD et un git revert ? Lequel utiliser en staging, et pourquoi ?

Le rollback dans Argo CD permet de redéployer une ancienne version de l'application sans modifier Git. Il peut donc y avoir une différence entre ce qui est déployé et ce qui est défini dans le dépôt.

Avec `git revert`, un nouveau commit est créé pour annuler les modifications d'un commit précédent, sans supprimer l'historique.

En staging, je choisirais `git revert` suivi d'un `git push`, car Argo CD détectera automatiquement la correction. Cela permet de garder Git comme source de vérité. De plus, le rollback Argo CD ne peut pas être utilisé lorsque la synchronisation automatique est activée.

### 5. Le Secret wiki-db n'est pas dans Git. Citer deux inconvénients et deux solutions utilisées en entreprise.

Les deux inconvénients sont :

- Si le namespace est supprimé, le Secret doit être recréé manuellement avant que les applications puissent fonctionner.
- La gestion et la rotation des mots de passe sont plus difficiles lorsqu'elles sont réalisées manuellement.

Deux solutions possibles en entreprise :

- **Sealed Secrets** : chiffrer le Secret avant de le versionner dans Git. Le contrôleur le déchiffre ensuite dans Kubernetes.
- **External Secrets Operator avec HashiCorp Vault** : stocker les mots de passe dans un coffre externe et les synchroniser vers Kubernetes.

Un Secret simplement encodé en base64 ne doit pas être ajouté à Git, car cet encodage ne constitue pas un chiffrement.

### 6. Pourquoi helm list -n wiki-prod ne montre-t-il rien alors que tout est déployé avec un chart Helm ?

Argo CD utilise Helm pour générer les manifests Kubernetes, comme avec la commande `helm template`. Ensuite, c'est Argo CD qui déploie et gère les ressources.

Il n'y a pas de `helm install`, donc aucune release Helm n'est enregistrée. C'est pour cette raison que `helm list -n wiki-prod` ne retourne pas de release pour cette application.

Pour vérifier le déploiement, on utilise plutôt `argocd app list` ou `kubectl get all -n wiki-prod`.

### 7. Que protège exactement l'AppProject ? Montrer en essayant de déployer dans default avec le projet wiki.

L'AppProject permet de limiter les droits des applications gérées par Argo CD. Dans mon projet `wiki`, seul mon fork GitHub est autorisé, et les applications ne peuvent être déployées que dans les namespaces `wiki-staging` et `wiki-prod` du cluster local.

La création de ressources au niveau du cluster est interdite. Les ResourceQuota et LimitRange ne peuvent pas non plus être gérées par les applications, car elles sont réservées à l'équipe plateforme.

J'ai également activé les avertissements concernant les ressources orphelines. Lors des vérifications, Argo CD a signalé le Secret `wiki-db` en staging, ce qui est normal puisqu'il a été créé manuellement en dehors de Git.

Ces restrictions concernent Argo CD et ne remplacent pas les permissions Kubernetes (RBAC).

Pour vérifier que le namespace `default` est interdit, il reste à exécuter la commande suivante :

```bash
argocd app create wiki-test-default \
  --project wiki \
  --repo https://github.com/AmeniHmd/Tp-weekend-g35.git \
  --path charts/wiki-platform \
  --dest-server https://kubernetes.default.svc \
  --dest-namespace default \
  --values values-staging.yaml
```

Résultat attendu : Argo CD refuse la destination, car elle n'est pas autorisée par le projet `wiki`. Si l'application est créée, ne pas la synchroniser. Le résultat réel reste à vérifier.

### 8. La sauvegarde est sur un PVC du même cluster. Pourquoi est-ce insuffisant en production réelle ? Que proposer ?

Dans ce TP, les sauvegardes sont stockées sur un PVC utilisant la StorageClass `local-path`. Si le disque, le nœud ou le cluster est perdu, il est possible de perdre à la fois la base et les sauvegardes. Les protections contre la suppression par Helm et Argo CD ne suffisent donc pas.

En production, je proposerais de copier les sauvegardes vers un stockage externe au cluster, par exemple un stockage objet S3, avec chiffrement, contrôle des accès et protection contre la suppression.

Il faudrait aussi tester régulièrement les restaurations et définir un RPO (quantité de données que l'on accepte de perdre, exprimée en durée) et un RTO (temps maximal acceptable pour rétablir le service).

## 2. Lot 5 – Scénarios d'exploitation

### S1 – Évolution et promotion staging → prod

#### Objectif

Protéger PostgreSQL avec une NetworkPolicy, vérifier son fonctionnement en staging, puis appliquer la même configuration en production.

#### Ce que j'ai fait

J'ai commencé par activer la NetworkPolicy dans `charts/wiki-platform/values-staging.yaml` :

```yaml
networkPolicy:
  enabled: true
```

J'ai également modifié la version du chart `wiki-platform` dans `Chart.yaml`, de `0.1.0` à `0.2.0`. Après la validation avec `helm lint`, j'ai effectué un commit et un push. Argo CD a ensuite synchronisé automatiquement le staging.

J'ai vérifié la création de la NetworkPolicy et identifié le CNI du cluster avec les commandes suivantes :

```bash
kubectl get networkpolicy -n wiki-staging
kubectl describe networkpolicy wiki-staging-networkpolicy -n wiki-staging
kubectl get pods -A | grep -Ei 'calico|flannel|cilium|weave|canal'
```

Le cluster utilise Calico, qui prend en charge les NetworkPolicies. La règle créée autorise uniquement les Pods du même namespace ayant le label `db-access=true` à joindre PostgreSQL sur le port TCP 5432.

Pour vérifier son fonctionnement, j'ai réalisé deux tests.

**Test 1 : Pod sans le label `db-access=true`**

```bash
kubectl run test-db --rm -it --image=postgres:16-alpine \
  -n wiki-staging -- pg_isready -h wiki-staging-postgresql -p 5432
```

J'ai obtenu le message `no response`. Le Pod n'a donc pas pu joindre PostgreSQL.

**Test 2 : Pod avec le label `db-access=true`**

```bash
kubectl run test-db-allowed --rm -it --image=postgres:16-alpine \
  --restart=Never --labels="db-access=true" -n wiki-staging -- \
  pg_isready -h wiki-staging-postgresql -p 5432
```

Cette fois, j'ai obtenu `accepting connections`. La connexion fonctionne lorsque le Pod possède le label attendu.

#### Promotion vers la production

Après ces tests, j'ai activé la NetworkPolicy dans `values-prod.yaml`, puis effectué un commit et un push.

Avant de lancer la synchronisation, j'ai consulté le diff dans la console Argo CD. J'ai constaté que l'application `wiki-prod` était `OutOfSync` mais toujours `Healthy`. Le diff affichait le passage du chart à la version `0.2.0` ainsi que l'ajout de la NetworkPolicy.

J'ai ensuite lancé la synchronisation manuelle et vérifié le résultat :

```bash
argocd app sync wiki-prod
kubectl get networkpolicy -n wiki-prod
argocd app list
```

#### Observations et conclusion

La NetworkPolicy `wiki-prod-networkpolicy` a bien été créée et les deux applications sont revenues à l'état `Synced / Healthy`.

Les tests en staging montrent que la NetworkPolicy est réellement appliquée par Calico. Le Pod sans label n'a pas accès à PostgreSQL, contrairement au Pod autorisé. Ce scénario m'a aussi permis de constater la différence entre les deux environnements : la modification est appliquée automatiquement en staging, alors qu'en production je dois vérifier le diff et déclencher la synchronisation.

La vérification de l'accès aux pages Wiki.js après l'activation de la NetworkPolicy reste à confirmer.

### S2 – Mauvaise version poussée en staging

À réaliser.

### S3 – Modification manuelle en prod (drift)

À réaliser.

### S4 – Sauvegarde et restauration

Une première sauvegarde a déjà été réalisée lors du déploiement. Il reste à tester la sauvegarde et la restauration de la page « Procédure VPN ».

### S5 – Désastre en staging

À réaliser.

## Références techniques

- [Kubernetes – StatefulSet](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
- [Argo CD – Sync phases and waves](https://argo-cd.readthedocs.io/en/stable/user-guide/sync-waves/)
- [Argo CD – Automated sync policy](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/)
- [Argo CD – Helm](https://argo-cd.readthedocs.io/en/stable/user-guide/helm/)
- [Argo CD – Projects](https://argo-cd.readthedocs.io/en/stable/user-guide/projects/)
