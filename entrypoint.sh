#!/bin/bash

SAXON="java ${JAVA_OPTIONS} -jar ${SAXON_JAR} env=${EXIST_ENV} context_path=${EXIST_CONTEXT_PATH} default_app_path=${EXIST_DEFAULT_APP_PATH} xquery_submission=${EXIST_XQUERY_SUBMISSION} xupdate_submission=${EXIST_XUPDATE_SUBMISSION} -xsl:${EXIST_HOME}/adjust-conf-files.xsl"

# who may submit XQuery and XUpdate to the REST interface
for setting in EXIST_XQUERY_SUBMISSION EXIST_XUPDATE_SUBMISSION; do
  case ${!setting} in
    ''|disabled|enabled|authenticated) ;;
    *)
      echo "${setting} must be disabled, enabled or authenticated, not '${!setting}'" >&2
      exit 1
      ;;
  esac
done

function adjust_config_files {
  ${SAXON} -s:${EXIST_HOME}/orig/conf.xml -o:${EXIST_HOME}/etc/conf.xml
  ${SAXON} -s:${EXIST_HOME}/orig/exist-webapp-context.xml -o:${EXIST_HOME}/etc/jetty/webapps/exist-webapp-context.xml
  ${SAXON} -s:${EXIST_HOME}/orig/controller-config.xml -o:${EXIST_HOME}/etc/webapp/WEB-INF/controller-config.xml
  ${SAXON} -s:${EXIST_HOME}/orig/web.xml -o:${EXIST_HOME}/etc/webapp/WEB-INF/web.xml
  ${SAXON} -s:${EXIST_HOME}/orig/jetty.xml -o:${EXIST_HOME}/etc/jetty/jetty.xml
}

# creates the deploy user (EXIST_DEPLOY_USER) if configured, then sets the
# admin password. With xquery-submission=authenticated, eXist 6.4.x refuses
# XQuery from admin, so deploy.sh needs another dba user (fixed in eXist 7.0).
function set_passwd {
  local adduser=""
  if [[ ${EXIST_DEPLOY_USER} ]]
  then
    local deploy_secret
    if [[ ${EXIST_DEPLOY_PASSWORD} ]]
    then
      deploy_secret=${EXIST_DEPLOY_PASSWORD}
    elif [[ -n ${EXIST_DEPLOY_PASSWORD+x} ]] && [[ ${EXIST_ENV} == "development" ]]
    then
      echo "setting empty password for deploy user ${EXIST_DEPLOY_USER}"
      deploy_secret=""
    else
      deploy_secret=`pwgen 24 -csn`
      echo "setting password of deploy user ${EXIST_DEPLOY_USER} to ${deploy_secret}"
    fi
    adduser="adduser ${EXIST_DEPLOY_USER}
${deploy_secret}
${deploy_secret}
dba"
  fi

  ${EXIST_HOME}/bin/client.sh -l -s -u admin -P "" << EOF
${adduser}
passwd admin
$1
$1
quit
EOF
  echo "do not delete" > ${EXIST_DATA_DIR}/.docker_secret
}

adjust_config_files

# now we are setting the admin password
# if the magic file ${EXIST_DATA_DIR}/.docker_secret exists
# we won't take any action because the password is already set
if [[ -s ${EXIST_DATA_DIR}/.docker_secret ]]
then
  echo "********************"
  echo "password already set"
  echo "********************"

# next, try to read the admin password from Docker secrets
# if the ${EXIST_PASSWORD_FILE} environment variable is set.
elif [[ -s ${EXIST_PASSWORD_FILE} ]]
then
  SECRET=`cat ${EXIST_PASSWORD_FILE}`
  echo "************************************"
  echo "setting password from Docker secrets"
  echo "************************************"
  set_passwd ${SECRET}

# next, look for the ${EXIST_PASSWORD} environment variable
# to set the password
elif [[ ${EXIST_PASSWORD} ]] && ! [[ -s ${EXIST_DATA_DIR}/.docker_secret ]]
then
  # read the password from the environment variable ${EXIST_PASSWORD}
  echo "*************************************************"
  echo "setting password from Docker environment variable"
  echo "NB: this is less secure than via Docker secrets"
  echo "*************************************************"
  set_passwd ${EXIST_PASSWORD}

# in a development environment we allow to explicitly set an empty password
elif [[ ${EXIST_PASSWORD} == "" ]] && [[ -n ${EXIST_PASSWORD+x} ]] && [[ ${EXIST_ENV} == "development" ]]
then
  echo "*************************************************"
  echo "setting empty password in development environment"
  echo "*************************************************"
  set_passwd ""

# finally fallback to generating a random password
else
  # generate a random password and output it to the logs
  SECRET=`pwgen 24 -csn`
  echo "********************************"
  echo "no admin password provided"
  echo "setting password to ${SECRET}"
  echo "********************************"
  set_passwd ${SECRET}
fi

# this fixes https://github.com/dracor-org/dracor-api/issues/321
export JDK_JAVA_OPTIONS=--add-opens=java.base/java.lang=ALL-UNNAMED --add-opens=java.base/java.lang.invoke=ALL-UNNAMED

# starting the database
exec ${EXIST_HOME}/bin/startup.sh
