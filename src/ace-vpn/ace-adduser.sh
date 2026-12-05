#!/usr/bin/env bash
set -euo pipefail
((UID == 0)) || { echo "Incorrect permissions. are you root?"; exit 1; }

umask 077

WG_DIR="${WG_DIR:-/etc/wireguard}"

usage(){
	cat <<- EOF
	Usage: ${0##*/} [-l|--label <label>]

	Labels map to networks via ${WG_DIR}/labels/<label>/ipv4.
	'infra' (172.17.0.0/19) and 'user' (172.17.32.0/19) are created
	automatically. To add another label:
	  mkdir -p ${WG_DIR}/labels/<label>
	  echo <subnet> > ${WG_DIR}/labels/<label>/ipv4
	EOF
}

LABEL=""
while (($#)); do
	case "$1" in
		-l|--label)
			[[ -n "${2:-}" ]] || { echo "$1 requires a value"; usage; exit 1; }
			LABEL="$2"
			shift 2
			;;
		--label=*)
			LABEL="${1#*=}"
			[[ -n "${LABEL}" ]] || { echo "--label requires a value"; usage; exit 1; }
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			echo "Unknown argument: $1"
			usage
			exit 1
			;;
	esac
done

# Create default label -> network mappings; never overwrite existing ones.
declare -A DEFAULT_LABELS=(
	[infra]="172.17.0.0/19"
	[user]="172.17.32.0/19"
)
for l in "${!DEFAULT_LABELS[@]}"; do
	[[ -f "${WG_DIR}/labels/${l}/ipv4" ]] && continue
	mkdir -p "${WG_DIR}/labels/${l}"
	echo "${DEFAULT_LABELS[$l]}" > "${WG_DIR}/labels/${l}/ipv4"
done

SUBNET=""
if [[ -n "${LABEL}" ]];
then
	[[ -f "${WG_DIR}/labels/${LABEL}/ipv4" ]] || {
		echo "Unknown label '${LABEL}'. Available labels:"
		ls "${WG_DIR}/labels" 2> /dev/null || echo "  (none, see --help)"
		exit 1
	}
	SUBNET="$(<"${WG_DIR}/labels/${LABEL}/ipv4")"
fi

ip2int(){
	local a b c d
	IFS=. read -r a b c d <<< "$1"
	echo $(( (a << 24) | (b << 16) | (c << 8) | d ))
}

int2ip(){
	echo "$(( ($1 >> 24) & 255 )).$(( ($1 >> 16) & 255 )).$(( ($1 >> 8) & 255 )).$(( $1 & 255 ))"
}

# Sets NET and BCAST (as integers) for the given CIDR subnet.
subnetBounds(){
	local mask=$(( (0xFFFFFFFF << (32 - ${1#*/})) & 0xFFFFFFFF ))
	NET=$(( $(ip2int "${1%/*}") & mask ))
	BCAST=$(( NET | (~mask & 0xFFFFFFFF) ))
}

# Usable host addresses: excludes network, broadcast and .1 (server/gateway).
inSubnet(){
	local n
	n="$(ip2int "$1")"
	subnetBounds "$2"
	(( n > NET + 1 && n < BCAST ))
}

declare -A USED=()
loadUsed(){
	local f ip
	for f in "${WG_DIR}"/users/*/ipv4; do
		[[ -f "${f}" ]] || continue
		ip="$(<"${f}")"
		USED[$(ip2int "${ip%/*}")]=1
	done
}

nextFreeIP(){
	local i
	subnetBounds "$1"
	for (( i = NET + 2; i < BCAST; i++ )); do
		[[ -v USED[$i] ]] || { echo "$(int2ip "$i")/32"; return 0; }
	done
}

preFlight(){
	target="${WG_DIR}/users"
	[[ -d "${target}" && -w "${target}" ]] || mkdir "${target}"
	loadUsed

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

	SUGGESTED=""
	[[ -z "${SUBNET}" ]] || SUGGESTED="$(nextFreeIP "${SUBNET}")"
	read -rp "Enter IP address for ${alias}${SUGGESTED:+ [${SUGGESTED}]}: " IPADDR
	IPADDR="${IPADDR:-${SUGGESTED}}"
	[[ -n "${IPADDR}" ]] || { echo "No IP address supplied! bailing!"; return 1; }
	[[ "${IPADDR}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$ ]] || { echo "Invalid IP address '${IPADDR}'! bailing!"; return 1; }
	[[ "${IPADDR}" == */* ]] || IPADDR+="/32"
	[[ ! -v USED[$(ip2int "${IPADDR%/*}")] ]] || { echo "${IPADDR%/*} is already in use! bailing!"; return 1; }
	[[ -z "${SUBNET}" ]] || inSubnet "${IPADDR%/*}" "${SUBNET}" || { echo "${IPADDR%/*} is not a usable address in ${SUBNET} (${LABEL})! bailing!"; return 1; }

	echo "${IPADDR}" > ipv4
	[[ -z "${LABEL}" ]] || echo "${LABEL}" > label

	popd > /dev/null || return 1
}

updateConfig(){
	cat <<- EOF >> "${WG_DIR}/ace.conf"
	
		#Added by wg-adduser.sh on $(date)
		#${alias}
		[Peer]
		PublicKey = ${PUBKEY}
		AllowedIPs = ${IPADDR}
		PresharedKey = ${PRESHARED_KEY}

	EOF
}

clientConf(){
	printf 'Done. Client configuration:\n\n'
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
