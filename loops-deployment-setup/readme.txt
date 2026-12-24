---------------------------------------------------------------

Copy mongo tar image

/var/installers/loop/mongodb/packages/rhel/helm/mongodb-14.13.0.tgz

untar the tar

update the HCL-loop-K8s-install.sh with the mongodb iMAGE path as below

helm upgrade --install ${MONGO_HELM_RELEASE_NAME} \
      --version ${MONGO_CHART_VERSION} \
      ${MONGO_INSTALL_OPTIONS} \
      --namespace=${MONGO_NAMESPACE} \
      --create-namespace \
      /var/installers/loop/mongodb/packages/rhel/helm/mongodb 1> /dev/null ||
----------------------------------------------------------------------

Set ucd-conf.yaml

curl --cacert /etc/docker/certs.d/registry.devopsloop.in:443/ca.crt -u dpr:devopsloop@123 https://registry.devopsloop.in/v2/loopimages/mongodb/tags/list

kubectl delete namespace devops-loop --force --grace-period 0

MongoDB:
ADMIN_USER=admin
ADMIN_PASSWORD=2ffc7d34ef42c3f88efeaefe5cf97100

LOOP_USER=loop
LOOP_PASSWORD=be1b7fdd6a39a9da6624d8c8a503e31a
LOOP_DB=loop
----------------------------------------------------------------------
Emissary Setup:

cd /var/installers/emissary
refer emissary-ingressemissary3.12.2.tar and emissary-crds_3.9.1.tar

Push emissary images to dpr:

docker login registry.devopsloop.in:443 -u dpr -p devopsloop@123
docker load -i emissary-ingressemissary3.12.2.tar
docker tag emissary:3.12.2 registry.devopsloop.in:443/loopimages/emissary:3.12.2
docker push  registry.devopsloop.in:443/loopimages/emissary:3.12.2

docker load -i emissary-crds_3.9.1.tar
docker tag emissary:3.9.1 registry.devopsloop.in:443/loopimages/emissary:3.9.1
docker push registry.devopsloop.in:443/loopimages/emissary:3.9.1


curl --cacert /etc/docker/certs.d/registry.devopsloop.in:443/ca.crt -u dpr:devopsloop@123 https://registry.devopsloop.in/v2/_catalog

curl --cacert /etc/docker/certs.d/registry.devopsloop.in:443/ca.crt -u dpr:devopsloop@123 https://registry.devopsloop.in/v2/_catalog | grep emissary

curl --cacert /etc/docker/certs.d/registry.devopsloop.in:443/ca.crt -u dpr:devopsloop@123 https://registry.devopsloop.in/v2/loopimages/emissary/tags/list

it will show below 2 tags one for above and 3.91 for this:
{"name":"loopimages/emissary","tags":["3.12.2","3.9.1"]}

docker login registry.devopsloop.in:443 -u dpr -p devopsloop@123
docker load -i kubectl-1-5-10.tar
docker tag kubectl:1.5.10 registry.devopsloop.in:443/loopimages/kubectl:1.5.10
docker push registry.devopsloop.in:443/loopimages/kubectl:1.5.10
it will give below output:
Loaded image: registry.devopsloop.in:443/loopimages/kubectl:1.5.10

curl --cacert /etc/docker/certs.d/registry.devopsloop.in:443/ca.crt -u dpr:devopsloop@123 https://registry.devopsloop.in/v2/loopimages/kubectl/tags/list

{"name":"loopimages/kubectl","tags":["1.22.13","1.5.10"]}
---------------------------------------------------------------------
If any issue execute below command:
kubectl delete -f emissary-crds-3.9.1.yaml

kubectl create ns emissary
kubectl create ns emissary-system

create secrets as below:
kubectl create secret docker-registry dprsecrets \
    --namespace emissary \
    --docker-username=dpr \
    --docker-password=devopsloop@123 \
    --docker-server=registry.devopsloop.in:443

kubectl create secret docker-registry dprsecrets \
    --namespace emissary-system \
    --docker-username=dpr \
    --docker-password=devopsloop@123 \
    --docker-server=registry.devopsloop.in:443

verify above two dpr secrets for emissary and emissary-system secrets using below:
kubectl get secrets -A

Just for verification optional execute below commands:
---------------------------------------------------------------
[admin@devsecops emissary]$ kubectl -n emissary-system get secrets dprsecrets -o yaml
apiVersion: v1
data:
  .dockerconfigjson: eyJhdXRocyI6eyJyZWdpc3RyeS5kZXZvcHNsb29wLmluOjQ0MyI6eyJ1c2VybmFtZSI6ImRwciIsInBhc3N3b3JkIjoiZGV2b3BzbG9vcEAxMjMiLCJhdXRoIjoiWkhCeU9tUmxkbTl3YzJ4dmIzQkFNVEl6In19fQ==
kind: Secret
metadata:
  creationTimestamp: "2026-12-03T21:40:31Z"
  name: dprsecrets
  namespace: emissary-system
  resourceVersion: "1735647"
  uid: 725d3185-77f9-4e80-a021-85ed6b70c137
type: kubernetes.io/dockerconfigjson
[admin@devsecops emissary]$ echo "eyJhdXRocyI6eyJyZWdpc3RyeS5kZXZvcHNsb29wLmluOjQ0MyI6eyJ1c2VybmFtZSI6ImRwciIsInBhc3N3b3JkIjoiZGV2b3BzbG9vcEAxMjMiLCJhdXRoIjoiWkhCeU9tUmxkbTl3YzJ4dmIzQkFNVEl6In19fQ==" | base64 -d
{"auths":{"registry.devopsloop.in:443":{"username":"dpr","password":"devopsloop@123","auth":"ZHByOmRldm9wc2xvb3BAMTIz"}}}[admin@devsecops emissary]$
[admin@devsecops emissary]$
[admin@devsecops emissary]$ echo "ZHByOmRldm9wc2xvb3BAMTIz" | base64 -d                                                                                           dpr:devopsloop@123[admin@devsecops emissary]$
-------------------------------------------------------------------------------------------------
Modiy  /var/installers/emissary/emissary-ingress/values.yaml as below:

image:
  # Emissary Ingress docker repo
  repository: registry.devopsloop.in/loopimages/emissary
  # Emissary Ingress docker tag
  tag: 3.12.2
  # Pod container image pull policy
  pullPolicy: IfNotPresent

canary:
  image:
    # Controlls the image repository for the canary deployment.
    repository: 'registry.devopsloop.in:443/loopimages/emissary'
    # Controlls the tag for the canary deployments image.repository. Uses the repository from the    
    main deployment if the canay.image.repository is not set.
    tag: '3.12.2'
    pullPolicy: IfNotPresent

# Image pull secrets
imagePullSecrets:
  - name: dprsecrets



Modify /var/installers/emissary/emissary-crds-3.9.1.yaml(repositry url and add secret) as below:

apiVersion: apps/v1
kind: Deployment

    spec:
      serviceAccountName: emissary-apiext
      imagePullSecrets:
        - name: dprsecrets
      containers:
        - name: emissary-apiext
          image: registry.devopsloop.in:443/loopimages/emissary:3.9.1
          imagePullPolicy: IfNotPresent
          command: [ "apiext", "emissary-apiext" ]

verify image path in below files:
cd /var/installers/emissary-ingress/templates
vi deployment-canary.yaml
 initContainers:
      {{- if and .Values.waitForApiext (eq .Values.waitForApiext.enabled true) }}
      - name: wait-for-apiext
        image: registry.devopsloop.in:443/loopimages/kubectl:1.5.10
        imagePullPolicy: IfNotPresent
        {{- with .Values.waitForApiext.securityContext }}

cd /var/installers/emissary-ingress/templates
vi deployment.yaml
initContainers:
      {{- if and .Values.waitForApiext (eq .Values.waitForApiext.enabled true) }}
      - name: wait-for-apiext
        image: registry.devopsloop.in:443/loopimages/kubectl:1.5.10
        imagePullPolicy: IfNotPresent
        {{- with .Values.waitForApiext.securityContext }}



[admin@devsecops emissary]$ kubectl apply -f emissary-crds-3.9.1.yaml
kubectl get pods -n emissary-system

it should show outoput as below:
----------------------------------------------------------------------------------
[admin@devsecops emissary]$ kubectl get pods -n emissary-system
NAME                              READY   STATUS    RESTARTS     AGE
emissary-apiext-7586dbb95-q2bsh   1/1     Running   0            10s
emissary-apiext-7586dbb95-rpk75   1/1     Running   1 (6s ago)   10s
emissary-apiext-7586dbb95-twcvj   1/1     Running   1 (4s ago)   10s
---------------------------------------------------------------------------------
[admin@devsecops emissary]$ kubectl get pods -n emissary-system
NAME                              READY   STATUS    RESTARTS        AGE
emissary-apiext-7586dbb95-q2bsh   1/1     Running   0               2m15s
emissary-apiext-7586dbb95-rpk75   1/1     Running   1 (2m11s ago)   2m15s
emissary-apiext-7586dbb95-twcvj   1/1     Running   1 (2m9s ago)    2m15s
[admin@devsecops emissary]$ kubectl get all -n emissary-system
NAME                                  READY   STATUS    RESTARTS        AGE
pod/emissary-apiext-7586dbb95-q2bsh   1/1     Running   0               2m24s
pod/emissary-apiext-7586dbb95-rpk75   1/1     Running   1 (2m20s ago)   2m24s
pod/emissary-apiext-7586dbb95-twcvj   1/1     Running   1 (2m18s ago)   2m24s

NAME                      TYPE        CLUSTER-IP       EXTERNAL-IP   PORT(S)   AGE
service/emissary-apiext   ClusterIP   10.107.135.100   <none>        443/TCP   2m24s

NAME                              READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/emissary-apiext   3/3     3            3           2m24s

NAME                                        DESIRED   CURRENT   READY   AGE
replicaset.apps/emissary-apiext-7586dbb95   3         3         3       2m24s
---------------------------------------------------------------------------------
modify file /var/installers/emissary/emissary-ingress.yaml with two changes
as below:
---------------------------------------------------------------------------------
imagePullSecrets:
        - name: dprsecrets ## # Image pull secrets      
      containers:
      - env:
        - name: HOST_IP
          valueFrom:
            fieldRef:
              apiVersion: v1
              fieldPath: status.hostIP
        - name: AMBASSADOR_NAMESPACE
          valueFrom:
            fieldRef:
              apiVersion: v1
              fieldPath: metadata.namespace
        - name: AGENT_CONFIG_RESOURCE_NAME
          value: emissary-ingress-agent-cloud-token
        image: registry.devopsloop.in:443/loopimages/emissary:3.12.2
        imagePullPolicy: IfNotPresent
  
    

command:
        - /bin/sh
        - -c
        image: registry.devopsloop.in:443/loopimages/kubectl:1.5.10
        imagePullPolicy: IfNotPresent
        name: wait-for-apiext
---------------------------------------------------------------------------------

[admin@devsecops emissary]$ kubectl wait --timeout=90s --for=condition=available deployment emissary-apiext -n emissary-system
deployment.apps/emissary-apiext condition met

helm upgrade --install emissary-ingress /var/installers/emissary/emissary-ingress --namespace emissary 

kubectl -n emissary wait --for condition=available --timeout=90s deploy -lapp.kubernetes.io/instance=emissary-ingress

kubectl patch service emissary-ingress -n emissary -p '{"spec": {"externalIPs": ["10.3.78.61"]}}'

kubectl patch -n emissary service emissary-ingress --patch-file emissary-ingress-service-ssh-patch.yaml
----------------------------------------------------------------------
kubectl get pv -A
kubectl get pvc -A
kubectl delete pv -A
kubectl delete pvc -A


-----------------------------------------------------------------------
Loop Installation:
cd /var/installers/hcl-install/hcl-devops-loop
cd scripts
make changes in below file
HCL-loop-K8s-install.sh

kubectl delete namespace devops-loop
kubectl delete pv 
kubectl create namespace devops-loop
kubectl create secret docker-registry hcl-entitlement-key \
    --namespace devops-loop \
    --docker-username=dpr \
    --docker-password=devopsloop@123 \
    --docker-server=registry.devopsloop.in:443

kubectl apply -f ucd-config.yaml
kubectl get cm user-script -o yaml

[root@ip-10-83-146-161 hcl-devops-loop]$ ./scripts/HCL-loop-K8s-install.sh
