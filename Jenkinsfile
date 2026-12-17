// Jenkins builds the image on its Docker agent and streams it to CT 102 over SSH.
// deploy/deploy.sh switches the frontend proxy after the inactive slot passes its health check.
// Credentials: agent-ssh (SSH key for root on CT 102).
pipeline {
  agent { label 'docker' }

  options {
    disableConcurrentBuilds()
    timeout(time: 90, unit: 'MINUTES')
    buildDiscarder(logRotator(numToKeepStr: '20'))
  }

  environment {
    DEPLOY_HOST = '10.42.1.2'
    SERVICE = 'web'
    VITE_API_BASE_URL = 'https://api.narackrock.com'
    VITE_GOOGLE_CLIENT_ID = '102734213714-c72qrc13u1gql1miloljae9qd890vrfb.apps.googleusercontent.com'
  }

  stages {
    stage('Build and deploy') {
      when { branch 'main' }
      steps {
        script {
          env.TAG = env.GIT_COMMIT.take(12)
          env.IMAGE = "narackrock-${env.SERVICE}:${env.TAG}"
        }
        withCredentials([
          sshUserPrivateKey(credentialsId: 'agent-ssh', keyFileVariable: 'SSH_KEY', passphraseVariable: 'SSH_PASSPHRASE'),
        ]) {
          sh '''#!/bin/bash
            set -euo pipefail
            # Load the (passphrase-protected) key into a private ssh-agent; host keys come from /etc/ssh/ssh_known_hosts.
            eval "$(ssh-agent -s)" > /dev/null
            askpass=$(mktemp)
            trap 'rm -f "$askpass"; ssh-agent -k > /dev/null' EXIT
            printf '#!/bin/sh\\nprintf "%%s\\\\n" "$SSH_PASSPHRASE"\\n' > "$askpass"
            chmod 0700 "$askpass"
            SSH_ASKPASS="$askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=none ssh-add "$SSH_KEY" < /dev/null
            remote() { ssh -o BatchMode=yes -o StrictHostKeyChecking=yes "root@$DEPLOY_HOST" "$@"; }

            docker build --pull --tag "$IMAGE" \\
              --build-arg VITE_API_BASE_URL \\
              --build-arg VITE_GOOGLE_CLIENT_ID .
            docker save "$IMAGE" | gzip -1 | remote 'gzip -d | docker load'
            docker image rm "$IMAGE" > /dev/null

            dir="/opt/narackrock/$SERVICE"
            remote "install -d -m 0700 '$dir'"
            remote "cat > '$dir/compose-blue-green.yaml.new' && mv '$dir/compose-blue-green.yaml.new' '$dir/compose-blue-green.yaml'" < deploy/compose.yaml
            remote sh -s -- "$TAG" < deploy/deploy.sh
          '''
        }
      }
    }
  }
}
