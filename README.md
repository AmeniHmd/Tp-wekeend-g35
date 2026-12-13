# Déploiement d'un wiki interne en GitOps – TP G35

Déploiement de Wiki.js et PostgreSQL sur Kubernetes avec Helm et Argo CD.

| Configuration | Staging | Production |
|---|---|---|
| Namespace / Application | `wiki-staging` | `wiki-prod` |
| Réplicas Wiki.js (état final) | 1 | 2 (HA) |
| Volume PostgreSQL | 1 Gi | 3 Gi |
| Sauvegarde | Non | Tous les jours à 2h, rétention configurée à 7 jours |
| Synchronisation | Automatique (prune, selfHeal) | Manuelle |
| URL | http://wiki-staging.tp.local | http://wiki.tp.local |

## 1. Prérequis

- Un cluster Kubernetes accessible avec `kubectl`.
- Git, Helm 4, OpenSSL, Argo CD et son CLI.
- Un contrôleur Ingress NGINX et une StorageClass par défaut.
- Un accès administrateur au cluster pour préparer le socle.

```bash
kubectl get nodes
kubectl get ingressclass
kubectl get sc
helm version
argocd app list
```

Si aucune StorageClass par défaut n'est disponible, installer `local-path` :

```bash
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/master/deploy/local-path-storage.yaml
kubectl patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
```

## 2. Récupérer le projet

```bash
git clone https://github.com/AmeniHmd/Tp-weekend-g35.git
cd Tp-weekend-g35
```

```text
platform/namespaces.yaml    # Namespaces, ResourceQuota et LimitRange
charts/postgresql/          # Chart PostgreSQL
charts/wiki-platform/       # Chart Wiki.js et dépendance PostgreSQL
argocd/appproject.yaml      # Restrictions de déploiement
argocd/applicationset.yaml  # Applications staging et production
```

## 3. Préparer les namespaces et les Secrets

```bash
kubectl apply -f platform/namespaces.yaml

for ns in wiki-staging wiki-prod; do
  kubectl -n "$ns" create secret generic wiki-db \
    --from-literal=password="$(openssl rand -base64 24)"
done
```

Créer les Secrets uniquement lors d'une installation neuve. Ne jamais les versionner ni remplacer le mot de passe d'une base existante sans procédure de rotation.

## 4. Préparer et valider les charts Helm

Depuis la racine du dépôt :

```bash
helm lint charts/postgresql --set auth.existingSecret=wiki-db
cd charts/wiki-platform
helm dependency build
helm lint . -f values-staging.yaml
helm lint . -f values-prod.yaml
helm template wiki-prod . -f values-prod.yaml
cd ../..
```

Pour une première installation, utiliser temporairement un seul réplica Wiki.js en production. Modifier `charts/wiki-platform/values-prod.yaml` :

```yaml
replicaCount: 1
ha: false
```

Conserver le reste des valeurs, notamment le nom de la base PostgreSQL. Sur un volume neuf, PostgreSQL initialise automatiquement la base configurée.

```bash
helm lint charts/wiki-platform -f charts/wiki-platform/values-prod.yaml
git add charts/wiki-platform/values-prod.yaml
git commit -m "fix(prod): initialise Wiki.js avec un seul replica"
git push
```

## 5. Déployer avec Argo CD

Vérifier que `sourceRepos` dans `appproject.yaml` et `repoURL` dans `applicationset.yaml` désignent le dépôt utilisé.

```bash
kubectl apply -f argocd/appproject.yaml -f argocd/applicationset.yaml
argocd app list
```

Le staging se synchronise automatiquement. Synchroniser manuellement la production après vérification des différences :

```bash
argocd app diff wiki-prod
argocd app sync wiki-prod --async
kubectl get pods,pvc,cronjob,job -n wiki-prod
```

Si le PVC de sauvegarde reste `Pending` avec `WaitForFirstConsumer`, attendre que le CronJob existe puis lancer une première sauvegarde pour provisionner le volume :

```bash
kubectl -n wiki-prod create job --from=cronjob/wiki-prod-backup backup-initial
kubectl get pvc -n wiki-prod
kubectl logs -f job/backup-initial -n wiki-prod
```

## 6. Configurer l'accès et initialiser Wiki.js

Identifier l'adresse et le port HTTP du contrôleur Ingress :

```bash
kubectl get svc -A | grep -i ingress
kubectl get ingress -n wiki-staging
kubectl get ingress -n wiki-prod
```

Sur la machine cliente, ajouter dans `/etc/hosts` (Linux) ou `C:\Windows\System32\drivers\etc\hosts` (Windows) :

```text
172.16.35.204 wiki-staging.tp.local
172.16.35.204 wiki.tp.local
```

L'adresse est celle du cluster du TP ; l'adapter à l'environnement. Utiliser le port HTTP exposé (80 dans notre cluster).

Ouvrir les deux URL et terminer l'assistant d'installation Wiki.js en renseignant un compte administrateur, un mot de passe dédié et la Site URL correspondante. Créer la page « Procédure VPN » en production.

## 7. Activer le mode HA en production

Après l'installation de Wiki.js, rétablir les valeurs finales dans `charts/wiki-platform/values-prod.yaml` :

```yaml
replicaCount: 2
ha: true
```

```bash
git add charts/wiki-platform/values-prod.yaml
git commit -m "fix(prod): active le mode HA apres initialisation"
git push
argocd app diff wiki-prod
argocd app sync wiki-prod
```

## 8. Vérifier le déploiement

```bash
argocd app list
kubectl get pods,pvc,ingress,job -n wiki-staging
kubectl get pods,pvc,ingress,cronjob,job -n wiki-prod
```

Résultats attendus : les deux applications sont `Synced / Healthy`, les Pods applicatifs sont `Running`, les PVC sont `Bound` et les Jobs de test sont `Complete`. Vérifier l'accès aux deux sites et à la page « Procédure VPN » en production.

Les sauvegardes de production sont planifiées par le CronJob `wiki-prod-backup`. Pour déclencher une sauvegarde à la demande :

```bash
kubectl -n wiki-prod create job --from=cronjob/wiki-prod-backup backup-manuel
kubectl logs -f job/backup-manuel -n wiki-prod
```

Les modifications applicatives sont réalisées dans Git, puis synchronisées par Argo CD. Aucun mot de passe ni fichier de sauvegarde ne doit être ajouté au dépôt. Les scénarios d'exploitation et les réponses aux questions sont traités séparément dans `REPONSES.md`.
