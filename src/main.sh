#!/usr/bin/bash

SCRIPT_PATH="$(readlink -f "${BASH_SOURCE}")"
SCRIPT_DIR=$(dirname -- "$(readlink -f "${BASH_SOURCE}")")
SCRIPT_NAME=$(basename -- "$(readlink -f "${BASH_SOURCE}")")
SCRIPT_PARENT=$(dirname "${SCRIPT_DIR}")

APP_NAME="${SCRIPT_PARENT##*/}"

PATH_CONFIG="${SCRIPT_PARENT}/config.cfg"
PATH_DEFAULTS="${SCRIPT_PARENT}/defaults.cfg"
VERSION=1.261208.1
# Array to collect users with stale backups
stale_users=()

# IMPORTS
source "${SCRIPT_DIR}/lib/alert.sh"
source "${SCRIPT_DIR}/lib/log.sh"
source "${SCRIPT_DIR}/lib/is_value_in_array.sh"

function main {

	# CONFIG & DEFAULTS
	if [[ -r "${PATH_CONFIG}" ]]; then
		source "${PATH_CONFIG}"
	else
		echo "<4>No config file found at ${PATH_CONFIG}. Using defaults ..."
		source "${PATH_DEFAULTS}"
	fi

	# CHECK internal dependencies
	for fctn in log alert; do
    	if ! declare -f "${fctn}" > /dev/null; then
        	echo "<3> Error: Required function missing: ${fctn}" >&2
        	exit 1
    	fi
	done
	
	# CHECK external dependencies
	for cmd in mail; do
    	if ! command -v "${cmd}" &> /dev/null; then
        	log "<3> Error: Required external command missing: ${cmd}" >&2
        	exit 1
    	fi
	done

	# CHECK vars
	for var in NAS_USER NAS_HOST NAS_PATH ALERT_AFTER_DAYS IGNORE_DIRS USER_SSH_KEY; do
		if [[ -z "${!var}" ]]; then
			log "<3> Required var missing: ${var}"
			exit 1
		fi
	done

	# Threshold in seconds (7 days * 86400 seconds/day)
	local threshold_seconds=$(( ALERT_AFTER_DAYS * 86400 ))
	local current_epoch=$(date +%s)

	# LOGIC
	# -----
	# Fetch directory names and their last modification timestamps (in epoch seconds) via SSH.
	# Using stat -c "%Y %n" on Linux (or find) over SSH to inspect remote directories.
	log "Connecting ${NAS_USER}@${NAS_HOST} with key ${USER_SSH_KEY} to retrieve backup data from ${NAS_PATH}"
	local remote_data=$(ssh -i "${USER_SSH_KEY}" -o ConnectTimeout=10 "${NAS_USER}@${NAS_HOST}" "find '${NAS_PATH}' -maxdepth 1 -mindepth 1 -type d -exec stat -c '%Y %n' {} +" 2>/dev/null)

	if [ ${?} -ne 0 ] || [ -z "${remote_data}" ]; then
		log "<3>ERROR: Failed to connect to NAS or retrieve backup data from ${NAS_PATH}."
		exit 1
	fi

	# Process each directory line returned from the remote shell
	while read -r mod_time dir_path; do
		[ -z "${mod_time}" ] && continue
		
		# Extract user folder name
		user_name=$(basename "${dir_path}")

		# Ignore user?
		if is_value_in_array "${user_name}" IGNORE_DIRS; then
			continue
		fi
		
		# Calculate difference in seconds
		age_seconds=$(( current_epoch - mod_time ))
		age_days=$(( age_seconds / 86400 ))
		
		if [ "${age_seconds}" -gt "${threshold_seconds}" ]; then
			stale_users+=("${user_name} (Last backup: ${age_days} days ago)")
		fi
	done <<< "${remote_data}"

	# ALERT & LOG
	# -----------
	if [ ${#stale_users[@]} -gt 0 ]; then
		# Construct email body
		msg=""
		msg+="Folgende User Accounts haben seit mehr als ${ALERT_AFTER_DAYS} Tagen kein Backup auf ${NAS_PATH} gemacht:\n\n"
		for entry in "${stale_users[@]}"; do
			msg+="  - ${entry}\n"
		done
		msg+="\nLieber Admin, check mal Vorta!"

		# alert
		alert "Fehlende Backups" "${msg}"

		# print
		echo
		echo "Folgende Accounts haben seit mehr als ${ALERT_AFTER_DAYS} Tagen kein Backup auf ${NAS_PATH} gemacht:"
		for entry in "${stale_users[@]}"; do
			echo "- ${entry}"
		done
	else
		log "All backups are up to date (within ${ALERT_AFTER_DAYS} days)."
	fi
}

main