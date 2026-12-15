#!/bin/bash

color() {
    STARTCOLOR="\e[$2";
    ENDCOLOR="\e[0m";
    export "$1"="$STARTCOLOR%b$ENDCOLOR" 
}
color info 96m
color success 92m 
color warning 93m 
color danger 91m 

# Always use new style docker compose command over `docker-compose`
DOCKER_COMPOSE="docker compose"

# Docker test
if ! docker ps &>/dev/null; then
	echo "Error: current user '$(whoami)' cannot run docker commands, this script WILL fail."
	echo "Instructions on how to add this user to docker group: https://docs.docker.com/engine/install/linux-postinstall/"
	exit 1
fi

printf $success "\nTAK Server setup script\n"
printf $info "\nStep 1. Download the official docker image as a zip file from https://tak.gov/products/tak-server \nStep 2. Place the zip file in this tak-server folder.\n"
printf $warning "\nYou should install this as a user. Elevated privileges (sudo) are only required to clean up a previous install eg. sudo ./scripts/cleanup.sh\n"

arch=$(dpkg --print-architecture)

DOCKERFILE=docker-compose.yml
TAK_HOSTNAME="tak.4ra.org"

# This allows you to set the UID/GID, currently sets to current users
HOST_UID=$(id -u)
GID=$(id -g)

if [ $arch == "arm64" ];
then
	DOCKERFILE=docker-compose.arm.yml
	printf "\nBuilding for arm64...\n" "info"
fi

### Check if required ports are in use by anything other than Docker
check_ports() {

    ports=(5432 8089 8443 8444 8446 9000 9001)

    for i in "${ports[@]}";
    do
        if ss --numeric --listening --tcp --no-header "sport = :$i" | grep -q .;
        then
            printf "$warning\nPort $i is already in use. Check which process is using it with: sudo ss -lntp 'sport = :$i'\n"
            exit 1
        else
            printf "$success\nPort $i is available."
        fi
    done

}

tak_folder () {
	### Check if the folder "tak" exists after previous install or attempt and remove it or leave it for the user to decide
	if [ -d "./tak" ] 
	then
	    printf $warning "\nDirectory 'tak' already exists. This will be removed along with the docker volume, do you want to continue? (y/n): "
	    read dirc
	    if [ $dirc == "n" ];
	    then
	    	printf "Exiting now.."
	    	sleep 1
	    	exit 0
	    elif [ $dirc == "no" ];
	    then
	    	printf "Exiting now.."
	    	sleep 1
	    	exit 0
	   	fi
		rm -rf tak
		rm -rf /tmp/takserver
		docker volume rm --force tak-server_db_data
	fi 
}

checksum () {
	printf "\nChecking for TAK server release files (..RELEASE.zip) in the directory....\n"
	sleep 1

	if [ "$(ls -hl *-RELEASE-*.zip 2>/dev/null)" ];
	then
		printf $warning "SECURITY WARNING: Make sure the checksums match! You should only download your release from a trusted source eg. tak.gov:\n"
		for file in *.zip;
		do
			printf "Computed MD5 Checksum: "
			md5sum $file
		done
		printf "\nVerifying checksums against known values for $file...\n"
		sleep 1
		printf "MD5 Verification: "
		md5sum --ignore-missing -c tak-md5checksum.txt
		if [ $? -ne 0 ];
		then
			printf $danger "SECURITY WARNING: The checksum is not correct, so the file is different. Do you really want to continue with this setup? (y/n): "
			read check
			if [ "$check" == "n" ];
			then
				printf "\nExiting now..."
				exit 0
			elif [ "$check" == "no" ];
			then
				printf "Exiting now..."
				exit 0
			fi
		fi
	else
		printf $danger "\n\tPlease download the release of docker image as per instructions in README.md file. Exiting now...\n\n"
		sleep 1
		exit 0
	fi
}

check_ports
tak_folder
if [ -d "tak" ] 
then
	printf $danger "Failed to remove the tak folder. You will need to do this as sudo: sudo ./scripts/cleanup.sh\n"
	exit 0
fi
checksum

# The actual container setup starts here

### Vars

release=$(ls -hl *.zip | awk '{print $9}' | cut -d. -f -2)

printf "$warning\nRelease version $release will be set up. Continue? (y/n): "
read -r confirm

if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
    printf "\nSetup cancelled.\n"
    exit 0
fi


## Set up directory structure
if [ -d "/tmp/takserver" ] 
then
	rm -rf /tmp/takserver
fi

# ifconfig?
export PATH=$PATH:/sbin
if ! command -v ifconfig
then
	printf $danger "\nRequire net-tools: apt-get install net-tools\n"
	exit 1
fi

# unzip or 7z?
if ! command -v unzip
then
	if ! command -v 7z
	then
		printf $danger "You require either unzip OR 7z to decompress the TAK release\n"
		exit 1
	else
		7z x $release.zip -o/tmp/takserver
	fi
else
	unzip $release.zip -d /tmp/takserver
fi

if [ ! -d "/tmp/takserver/$release/tak" ] 
then
	printf $danger "A decompressed folder was NOT found at /tmp/takserver/$release\n"
	exit 1
fi

mv -f /tmp/takserver/$release/tak ./
chown -R $USER:$USER tak

# Ensure Hardened startup scripts are executable
find tak -type f -name '*.sh' -exec chmod a+x {} +

# This config uses a docker alias of postgresql://tak-database:5432/
cp ./CoreConfig.xml ./tak/CoreConfig.xml

## Set admin username and password and ensure it meets validation criteria
user="admin"
pwd="$(LC_ALL=C tr -dc '[:alpha:][:digit:]' </dev/urandom | head -c 125)"
password=$pwd"Meh1!"

## Set postgres password and ensure it meets validation criteria
pgpwd="$(LC_ALL=C tr -dc '[:alpha:][:digit:]' </dev/urandom | head -c 125)"
pgpassword=$pgpwd"Meh1!"

# Interactive network interface selection
printf "\n%s\n" "Network configuration"
printf "%s\n\n" "Select the network interface that TAK Server clients will use to connect to this server."
printf "%s\n\n" "Choose an interface with an IP address reachable by your TAK clients."

interfaces=()

while IFS= read -r line; do
    name=$(awk -F': ' '{print $2}' <<< "$line" | cut -d'@' -f1)

    # Skip loopback
    [[ "$name" == "lo" ]] && continue

    ip_address=$(ip -4 -o addr show dev "$name" scope global | awk '{print $4}' | cut -d/ -f1 | head -n1)

    state=$(ip -o link show dev "$name" | awk '{print $9}')

    case "$name" in
        en*|eth*) type="Ethernet" ;;
        wl*)      type="Wi-Fi" ;;
        wwan*)    type="Mobile" ;;
        *)        type="Other" ;;
    esac

    interfaces+=("$name|${ip_address:-No IPv4 address}|${type}|${state:-UNKNOWN}")

done < <(ip -o link show)

if [ "${#interfaces[@]}" -eq 0 ]; then
    printf "$danger\nNo network interfaces found.\n"
    exit 1
fi

printf "%-5s %-18s %-18s %-12s %-10s\n" \
    "No." "Interface" "IPv4 Address" "Type" "State"

printf '%s\n' "----------------------------------------------------------------"

for i in "${!interfaces[@]}"; do
    IFS='|' read -r name ip_address type state <<< "${interfaces[$i]}"
    printf "%-5s %-18s %-18s %-12s %-10s\n" \
        "$((i+1))" "$name" "$ip_address" "$type" "$state"
done

printf "\n"
read -r -p "Select interface number: " selection

if [[ ! "$selection" =~ ^[0-9]+$ ]] ||
   (( selection < 1 || selection > ${#interfaces[@]} )); then
    printf "$danger\nInvalid selection. Setup cancelled.\n"
    exit 1
fi

IFS='|' read -r eth_interface selected_ip type state <<< "${interfaces[$((selection-1))]}"

if [[ "$selected_ip" == "No IPv4 address" ]]; then
    printf "$danger\nSelected interface has no IPv4 address. Setup cancelled.\n"
    exit 1
fi

if [[ "$state" != "UP" ]]; then
    printf "$danger\nSelected interface is not UP.\n"
fi

printf "\nSelected network interface:\n"
printf "  Interface: %s\n" "$eth_interface"
printf "  IP address: %s\n" "$selected_ip"
printf "  Type:      %s\n" "$type"

IP="$selected_ip"

#NIC=$(route | grep default | awk '{print $8}' | head -n 1)
IP=$(ip addr show $eth_interface | grep -m 1 "inet " | awk '{print $2}' | cut -d "/" -f1)

printf $info "\nProceeding with IP address: $IP\n"
sed -i "s/password=\".*\"/password=\"${pgpassword}\"/" tak/CoreConfig.xml
# Replaces HOSTIP for rate limiter and Fed server. Database URL is a docker alias of tak-database
sed -i "s/HOSTIP/$IP/g" tak/CoreConfig.xml

# Replaces takserver.jks with $IP.jks
# sed -i "s/takserver.jks/$TAK_HOSTNAME.jks/g" tak/CoreConfig.xml
# We don't need the above anymore as we're just gonna leave it as takserver.jks

# Better memory allocation:
# By default TAK server allocates memory based upon the *total* on a machine. 
# In the real world, people not on a gov budget use a server for more than one thing.
# Instead we allocate a fixed amount of memory
#read -p "Enter the amount of memory to allocate, in kB. Default 4000000 (4GB): " mem
if [ -z "$mem" ];
then
	mem="4000000"
fi

sed -i "s%\`awk '/MemTotal/ {print \$2}' /proc/meminfo\`%$mem%g" tak/setenv.sh

## Set variables for generating CA and client certs
printf $warning "SSL setup. Hit enter (x4) to accept the defaults:\n"
read -p "Country (for cert generation). Default [GB] : " country
read -p "State (for cert generation). Default [North Yorkshire] : " state
read -p "City (for cert generation). Default [Topcliffe]: " city
read -p "Organizational Unit (for cert generation). Default [4RA]: " orgunit

if [ -z "$country" ];
then
	country="GB"
fi

if [ -z "$state" ];
then
	state="North Yorkshire"
fi

if [ -z "$city" ];
then
	city="Topcliffe"
fi

if [ -z "$orgunit" ];
then
	orgunit="4RA"
fi

# Update local env
export COUNTRY="$country"
export STATE="$state"
export CITY="$city"
export ORGANIZATIONAL_UNIT="$orgunit"


# Writes variables to a .env file for docker-compose
# TODO - change this VIDEO_ADVERTISED_HOST to the correct host or DNS name
cat << EOF > .env
COUNTRY="$country"
STATE="$state"
CITY="$city"
ORGANIZATIONAL_UNIT="$orgunit"
VIDEO_ADVERTISED_HOST=192.168.0.41
ADMIN_CERT_NAME="admin"
ADMIN_CERT_PASS="atakatak"
EOF

### Update cert-metadata.sh with configured country. Fallback to US if variable not set.
sed -i -e 's/COUNTRY=US/COUNTRY=${COUNTRY}/' $PWD/tak/certs/cert-metadata.sh


### Runs through setup, starts both containers
$DOCKER_COMPOSE --file $DOCKERFILE up  --force-recreate -d

# Allow the TAK container user to write configuration files in /opt/tak
# Allow the TAK container user (UID 1001, GID 0) to write
# runtime configuration and logs without changing file ownership.
$DOCKER_COMPOSE exec --user root tak bash -c '
    chgrp 0 /opt/tak /opt/tak/logs
    chmod 2775 /opt/tak /opt/tak/logs

    if [ -f /opt/tak/logs/takserver.log ]; then
        chgrp 0 /opt/tak/logs/takserver.log
        chmod 664 /opt/tak/logs/takserver.log
    fi
'

### Checking if the container is set up and ready to set the certificates

while :
do
	sleep 5 # let the PG stderr messages conclude...
	printf $warning "------------CERTIFICATE GENERATION--------------\n"
	$DOCKER_COMPOSE exec tak bash -c "cd /opt/tak/certs && ./makeRootCa.sh --ca-name CRFtakserver"
	if [ $? -eq 0 ];
	then
		$DOCKER_COMPOSE exec tak bash -c "cd /opt/tak/certs && ./makeCert.sh server $TAK_HOSTNAME && mv files/$TAK_HOSTNAME.jks files/takserver.jks"
		if [ $? -eq 0 ];
		then
			$DOCKER_COMPOSE exec tak bash -c "cd /opt/tak/certs && ./makeCert.sh client $user"	
			if [ $? -eq 0 ];
			then
				# Set permissions so user can write to certs/files
				# The ubuntu user has uid 1000 which should map to our host user id 1000. Type 'id' to find yours :)
				#$DOCKER_COMPOSE exec --user root tak chown -R "$HOST_UID:$GID" /opt/tak/certs/
				#$DOCKER_COMPOSE stop tak
				break
			fi
		else
			sleep 5
		fi
	fi
done

printf $info "Creating certificates for 2 users in tak/certs/files for a quick setup via TAK's import function\n"

# Make 2 users
#$DOCKER_COMPOSE exec tak bash -c "cd /opt/tak/certs && ./makeCert.sh client user1"
#$DOCKER_COMPOSE exec tak bash -c "cd /opt/tak/certs && ./makeCert.sh client user2"
# $DOCKER_COMPOSE exec --user root tak chown -R "$HOST_UID:$GID" /opt/tak/certs/

#./scripts/certDP.sh $IP user1
#./scripts/certDP.sh $IP user2

printf $info "Waiting for TAK server to connect to DB. This should loop several times only...\n"
#$DOCKER_COMPOSE start tak
sleep 5

### Checks if java is fully initialised
while :
do
	sleep 5
	$DOCKER_COMPOSE exec tak bash -c "cd /opt/tak/ && java -jar /opt/tak/utils/UserManager.jar usermod -A -p $password $user"
	if [ $? -eq 0 ];
	then
		$DOCKER_COMPOSE exec tak bash -c "cd /opt/tak/ && java -jar utils/UserManager.jar certmod -A certs/files/$user.pem"
		if [ $? -eq 0 ]; 
		then
			$DOCKER_COMPOSE exec tak bash -c "java -jar /opt/tak/db-utils/SchemaManager.jar upgrade"
			if [ $? -eq 0 ];
			then

				break
			else
				sleep 5
			fi
		else
			sleep 5
		fi
	else
		printf $info "No joy with DB at $IP, will retry in 5s. If this loops more than 10 times give up.\n" 
	fi
done

cp ./tak/certs/files/$user.p12 .
cp ./tak/certs/files/ca.pem .

### Post-installation message to user including randomly generated passwrods to use for account and PostgreSQL
docker container ls

printf $warning "\n\nImport the $user.p12 certificate from this folder to your browser's certificate store as per the README.md file\n"
printf $success "Login at https://$TAK_HOSTNAME:8443 with your admin account. No need to run the /setup step as this has been done.\n" 
printf $info "Certificates and .zip data packages are in tak/certs/files \n\n" 
printf $success "Setup script completed successfully.\n\n"
printf $success"---------PASSWORDS----------------\n\n"
printf $success "Admin user name: $user\n" # Web interface default user name
printf $success "Admin password: $password\n" # Web interface default random password created during setup
printf $success "PostgreSQL password: $pgpassword\n\n" # PostgreSQL password randomly generated during set up
printf $success "---------PASSWORDS----------------\n\n"
printf $warning "MAKE A NOTE OF YOUR PASSWORDS. THEY WON'T BE SHOWN AGAIN.\n"
printf $info "Docker containers should automatically start with the Docker service from now on.\n"
