#!/usr/bin/env bash
set -euo pipefail
((UID == 0)) || { echo "Incorrect permissions. are you root?"; exit 1; }

umask 077

preFlight(){
	target="/etc/wireguard/users"
	[[ -d "${target}" && -w "${target}" ]] || mkdir "${target}"

	read -rp "Enter alias for new user: " alias
	[[ -n "${alias}" ]] || { echo "No alias supplied! bailing!"; return 1; }

	mkdir -p "${target}/${alias}"
	pushd "${target}/${alias}" > /dev/null || return 1

	read -rp "Enter pubkey for ${alias} (or press enter to generate a new one): " PUBKEY
	PRIVATEKEY=""
	if [[ -z "${PUBKEY}" ]];
	then
		wg genkey | tee privatekey | wg pubkey > publickey
		PUBKEY="$(cat publickey)"
		PRIVATEKEY="$(cat privatekey)"
	fi

	wg genpsk > preshared_key
	PRESHARED_KEY="$(cat preshared_key)"

	read -rp "Enter IP address for ${alias} (in CIDR notation): " IPADDR
	[[ -n "${IPADDR}" ]] || { echo "No IP address supplied! bailing!"; return 1; }
	echo "${IPADDR}" > ipv4

	popd > /dev/null || return 1
}

updateConfig(){
	cat <<- EOF >> /etc/wireguard/ace.conf
		#Added by wg-adduser.sh on $(date)
		#${alias}
		[Peer]
		PublicKey = ${PUBKEY}
		AllowedIPs = ${IPADDR}
		PresharedKey = ${PRESHARED_KEY}

	EOF
}

clientConf(){
	printf 'Done. Client configuration:\n'
	cat <<- EOF
	[Interface]
	Address = ${IPADDR}
	PrivateKey = ${PRIVATEKEY:-<client private key>}

	[Peer]
	PublicKey = PJxxUtQMTtFbM/JteTa3OfEoGBLBr9aaaMrpMXil4Aw=
	PresharedKey = ${PRESHARED_KEY}
	Endpoint = ace.cicrwu.org:51820
	PersistentKeepalive = 20
	EOF
}

preFlight || exit 1
updateConfig
clientConf
