#!/bin/bash


export EASYRSA_PKI="/etc/openvpn/easy-rsa/pki"
ACTION=$1
CLIENT=$2
HOST=$(hostname)
CLIENTDIR="/opt/openvpn/clients"

R="\e[0;91m"
G="\e[0;92m"
W="\e[0;97m"
B="\e[1m"
C="\e[0m"

if [ $# -lt 1 ]
then
    echo -e "${W}usage:\nsudo ./manage.sh create/revoke <username>\nsudo ./manage.sh status\nsudo ./manage.sh send <username> <email>${C}"
    exit 1
fi

# Function to create the zip file for the specified username
create_zip_file() {
    local username="$1"
    local openvpn_base="/opt/openvpn/clients/$username"
    local google_auth_base="/opt/openvpn/google-auth/$username.png"
    local zip_file="/opt/openvpn/clients/${username}.zip"

    # Create a zip file with the contents of the client directory and the Google Authenticator image
    zip -r "$zip_file" -j "$google_auth_base" "$openvpn_base"/*

    # Check if the zip file was created successfully
    if [ $? -eq 0 ]; then
        echo "Successfully created zip file: $zip_file"
    else
        echo "Failed to create zip file: $zip_file"
        exit 1
    fi
}

# Function to install the zip utility if it does not exist
install_zip_utility() {
    # Check if the zip command exists
    if ! command -v zip &>/dev/null; then
        echo "zip utility not found. Installing zip..."

        # Detect the package manager and install zip accordingly
        if command -v apt-get &>/dev/null; then
            sudo apt-get update && sudo apt-get install -y zip
        else
            echo "Unable to determine package manager or unsupported system. Please install zip manually."
            exit 1
        fi

        # Verify that zip was installed successfully
        if ! command -v zip &>/dev/null; then
            echo "Failed to install zip utility. Please install zip manually."
            exit 1
        else
            echo "zip utility installed successfully."
        fi
    fi
}

function emailProfile() {

    CLIENT=$1
    PASSWORD=$2

    ### Email the profile to the user
    hostlist=$(cat /etc/hosts | grep -v "#" | grep -v "localhost" | grep -v "127.0.0.1" | grep -v -e "^$")

    content="""
##########    OpenVPN connection profile (${HOST})  ###################

use the attached VPN profile to connect using Tunnelblick or OpenVPN Connect.


VPN usename: ${CLIENT}
VPN password:  ${PASSWORD}

user attached QR code to register your 2 Factor Authentication with Authy.

If DNS is not working, you can use the /etc/hosts list below to connect to hosts:
----------------------------------------
${hostlist}

    """
    echo "${content}" | mailx -s "Your OpenVPN profile" -a "${CLIENTDIR}/${CLIENT}/${CLIENT}.ovpn" -a "/opt/openvpn/google-auth/${CLIENT}.png" -r "Devops<devops@company.com>" "${CLIENT}@company.com" || { echo "${R}${B}error mailing profile to client: ${CLIENT}${C}"; exit 1; }
}

function newClient() {

   # --- Vérification OS ---
    if [ ! -f /etc/os-release ]; then
        echo "Impossible de détecter l'OS."
        exit 1
    fi

    . /etc/os-release

    # Vérification distribution
    if [ "$ID" != "ubuntu" ]; then
        echo "Ce script est supporté uniquement sur Ubuntu"
        exit 1
    fi

    # Vérification version minimale (20.04)
    UBUNTU_MIN_MAJOR=20
    UBUNTU_MIN_MINOR=04

    OS_MAJOR="${VERSION_ID%%.*}"
    OS_MINOR="${VERSION_ID##*.}"

    if (( OS_MAJOR < UBUNTU_MIN_MAJOR )) || \
       (( OS_MAJOR == UBUNTU_MIN_MAJOR && OS_MINOR < UBUNTU_MIN_MINOR )); then
        echo "${R}Ubuntu ${UBUNTU_MIN_MAJOR}.${UBUNTU_MIN_MINOR} ou plus récent est requis (version détectée: ${VERSION_ID})${C}"
        exit 1
    fi

  :<<'END'
    echo ""
    echo "Tell me a name for the client."
    echo "The name must consist of alphanumeric characters. It may also include an underscore or a dash."

    # Validate the client name
    until [[ $CLIENT =~ ^[a-zA-Z0-9_-]+$ ]]; do
        read -rp "Client name: " -e CLIENT
    done
END

    # Check if the client already exists
    CLIENTEXISTS=$(tail -n +2 /etc/openvpn/easy-rsa/pki/index.txt | grep -c -E "/CN=$CLIENT$")
    if [[ $CLIENTEXISTS -ne 0 ]]; then
        echo -e "${R}${B}The specified client CN was already found in easy-rsa, please choose another name.${C}"
        exit 1
    fi

    # Prompt for password option
    #echo ""
    #echo "Do you want to protect the configuration file with a password?"
    #echo "(e.g. encrypt the private key with a password)"
    #echo "1) Add a passwordless client"
    #echo "2) Use a password for the client"

    #until [[ $PASS =~ ^[1-2]$ ]]; do
    #    read -rp "Select an option [1-2]: " -e -i 2 PASS
    #done

    # Create the system user without a home directory and with nologin shell
    useradd -M -s /usr/sbin/nologin "$CLIENT"
    if [[ $? -ne 0 ]]; then
        echo -e "${R}${B}Failed to create system user. Exiting.${C}"
        exit 1
    fi

    # Generate a random password for the system user
    RANDOM_PASSWORD=$(openssl rand -base64 12)
    echo "$CLIENT:$RANDOM_PASSWORD" | chpasswd

    # Create the client directory if it does not exist
    mkdir -p "$CLIENTDIR/$CLIENT"
    FILE_PATH="$CLIENTDIR/$CLIENT/pass.txt"

    # Generate a random password for the private key (if necessary)
    # if [[ $PASS == "2" ]]; then
        PRIVATE_KEY_PASSWORD=$(openssl rand -base64 12)
        echo -e "${G}Generated random password for private key.${C}"

        # Build the client with the generated password for the private key
        /etc/openvpn/easy-rsa/easyrsa --batch --passout=pass:"$PRIVATE_KEY_PASSWORD" build-client-full "$CLIENT"

        # Save the private key password and user password to a file in CLIENTDIR
        echo "user password: $RANDOM_PASSWORD" > "$FILE_PATH"
        echo "private key pass: $PRIVATE_KEY_PASSWORD" >> "$FILE_PATH"
    # else
        # Build the client without password for the private key
        # /etc/openvpn/easy-rsa/easyrsa --batch build-client-full "$CLIENT" nopass

        # Save only the user password to a file in CLIENTDIR
        # echo "user password: $RANDOM_PASSWORD" > "$FILE_PATH"
    # fi

    # Set restrictive permissions for the password file
    chmod 600 "$FILE_PATH"
    echo -e "${G}Passwords saved to $FILE_PATH${C}"

    # Generate the custom client.ovpn file in CLIENTDIR
    cp /etc/openvpn/client-template.txt "$CLIENTDIR/$CLIENT/${CLIENT}.ovpn"
    {
        echo 'static-challenge "Entrer le code OTP: " 1'
        echo 'auth-user-pass'
        echo "<ca>"
        cat "/etc/openvpn/easy-rsa/pki/ca.crt"
        echo "</ca>"

        echo "<cert>"
        awk '/BEGIN/,/END CERTIFICATE/' "/etc/openvpn/easy-rsa/pki/issued/$CLIENT.crt"
        echo "</cert>"

        echo "<key>"
        cat "/etc/openvpn/easy-rsa/pki/private/$CLIENT.key"
        echo "</key>"

        # Include tls-crypt or tls-auth in the client configuration file
        if grep -qs "^tls-crypt" /etc/openvpn/server.conf; then
            echo "<tls-crypt>"
            cat /etc/openvpn/tls-crypt.key
            echo "</tls-crypt>"
        elif grep -qs "^tls-auth" /etc/openvpn/server.conf; then
            echo "key-direction 1"
            echo "<tls-auth>"
            cat "/etc/openvpn/tls-auth.key"
            echo "</tls-auth>"
        fi
    } >> "$CLIENTDIR/$CLIENT/${CLIENT}.ovpn"

    echo ""
    echo -e "${G}The configuration file has been written to $CLIENTDIR/$CLIENT/${CLIENT}.ovpn.${C}"
#    echo "Download the .ovpn file from the client directory and import it in your OpenVPN client."

    # Google Authenticator setup
    GA_DIR="/opt/openvpn/google-auth"

    # Create the Google Authenticator directory if it does not exist
    mkdir -p "$GA_DIR"

    # Generate the Google Authenticator profile for the user
    GA_FILE="$GA_DIR/$CLIENT"
    QR_CODE="$GA_DIR/$CLIENT.png"

    google-authenticator -t -d -f -r 3 -R 30 -W -C -s "$GA_FILE" || { echo "Error generating Google Authenticator profile for $CLIENT"; exit 1; }

    # Create the QR code for the user
    secret=$(head -n 1 "$GA_FILE")
    qrencode -t PNG -o "$QR_CODE" "otpauth://totp/$CLIENT@$HOST?secret=$secret&issuer=openvpn" || { echo "Error generating QR code for $CLIENT"; exit 1; }

    echo -e "${G}Google Authenticator profile generated for $CLIENT at $GA_FILE${C}"
    echo -e "${G}QR code saved to $QR_CODE${C}"

    # Grant appropriate permissions
    chmod 600 "$GA_FILE"
    chmod 600 "$QR_CODE"

    exit 0
}

send_client_zip() {

    # --- Récupération des paramètres ---
    local username="$1"
    local recipient="$2"

    if [ -z "$username" ] || [ -z "$recipient" ]; then
        echo -e "${B}Usage: ./manage.sh send <username> <email>${C}"
        return 1
    fi

    # Install the zip utility if it does not exist
    install_zip_utility

    # --- Installation mutt si nécessaire ---
    if ! command -v mutt >/dev/null 2>&1; then
        echo "Installation de mutt..."
        apt update && apt install -y mutt || {
        echo -e "${R}Échec de l'installation de mutt${C}"
        exit 1
        }
    fi

    create_zip_file "$username"
    ZIP_FILE="/opt/openvpn/clients/${username}.zip"

    if [ ! -f "$ZIP_FILE" ]; then
        echo -e "${R}zip file not found: $ZIP_FILE${C}"
        exit 1
    fi

    # --- Config mutt temporaire ---
    MUTTRC=$(mktemp)

# server mail below

    cat > "$MUTTRC" <<EOF
set smtp_url = ""
set from = "noreply-openVPN@bible.ch"
set realname = "OpenVPN Server"
unset ssl_starttls
set ssl_force_tls = no
set smtp_authenticators = ""
set copy = no
EOF

    # --- Envoi mail ---
    echo "Bonjour,

Vous trouverez en pièce jointe votre configuration OpenVPN.

Cordialement,

PS: ne pas répondre à cet email" | \
    mutt \
        -F "$MUTTRC" \
        -s "Configuration OpenVPN - ${username}" \
        -c assistance@bible.ch \
        "$recipient" \
        -a "$ZIP_FILE"

    STATUS=$?

    rm -f "$MUTTRC"

    if [ $STATUS -ne 0 ]; then
        echo "Échec de l'envoi de l'email"
        exit 1
    fi

}

# Main script starts here ============================

# Check if the script is being run as root
if [ "$(id -u)" -ne 0 ]; then
    echo "Please run this script as root."
    exit 1
fi

if [ "${ACTION}" != "create" ] && \
   [ "${ACTION}" != "revoke" ] && \
   [ "${ACTION}" != "status" ] && \
   [ "${ACTION}" != "send" ]; then

    echo -e "${W}usage:\n\
sudo ./manage.sh create <username>\n\
sudo ./manage.sh revoke <username>\n\
sudo ./manage.sh status\n\
sudo ./manage.sh send <username> <email>${C}"
    exit 1
fi

if [ "${ACTION}" == "create" ]
then

    [ -z "$2" ] && { echo -e "${R}Provide a username${C}"; exit 1; }

    # Interdire certains noms d'utilisateurs réservés
    case "${CLIENT,,}" in
        ca|admin|administrator|root|test)
            echo -e "${R}${B}The username '$CLIENT' is not allowed.${C}"
            exit 1
            ;;
    esac

    newClient "$CLIENT" || {
        echo -e "${R}${B}Error creating new client${C}"
        exit 1
    }
    # Optional: Provide a success message if newClient completes successfully
    echo -e "${G}New client has been created successfully.${C}"
fi

if [ "${ACTION}" == "revoke" ]
then

    [ -z "${CLIENT}" ] &&  { echo -e "${R}Provide a username to revoke${C}"; exit 1; }

    cd /etc/openvpn/easy-rsa/ || exit 1

    ./easyrsa --batch revoke "${CLIENT}"
    EASYRSA_CRL_DAYS=3650 ./easyrsa gen-crl
    rm -f "pki/reqs/${CLIENT}.req*"
    rm -f "pki/private/${CLIENT}.key*"
    rm -f "pki/issued/${CLIENT}.crt*"
    rm -f /etc/openvpn/crl.pem
    cp /etc/openvpn/easy-rsa/pki/crl.pem /etc/openvpn/crl.pem
    chmod 644 /etc/openvpn/crl.pem

    # remove client from PKI index
    sed -i "/CN=${CLIENT}$/d" /etc/openvpn/easy-rsa/pki/index.txt

    # remove user OS acct that was created by OpenVPN manage.sh script
    id "${CLIENT}" && userdel -r -f "${CLIENT}"

    rm -rf "${CLIENTDIR:?}/${CLIENT:?}"

    echo -e "${G}VPN access for $CLIENT is revoked${C}"
fi

if [ "${ACTION}" == "status" ]
then
    cat /etc/openvpn/easy-rsa/pki/index.txt | grep "^V" | grep -v "server_"
fi

if [ "${ACTION}" == "send" ]
then
    [ -z "$2" ] && { echo -e "${R}Provide a username to send zip file with login credentials${C}"; exit 1; }
    [ -z "$3" ] && { echo -e "${R}Provide an email address${C}"; exit 1; }

    CLIENT="$2"
    EMAIL="$3"

    # Define the base directories
    openvpn_base="/opt/openvpn/clients/$username"
    google_auth_base="/opt/openvpn/google-auth/$username.png"

    # Check if the specified client directory exists
    if [ ! -d "$openvpn_base" ]; then
        echo "Client directory for '$username' does not exist: $openvpn_base"
    fi

    # Check if the Google Authenticator image file exists
    if [ ! -f "$google_auth_base" ]; then
        echo "Google Authenticator image for '$username' does not exist: $google_auth_base"
    fi

    send_client_zip "$CLIENT" "$EMAIL" || {
        echo -e "${R}${B}Error sending zip file to ${CLIENT}${C}"
        exit 1
    }

    echo -e "${G}Email sent to ${CLIENT} (${EMAIL}) with a copy to assistance@bible.ch${C}"
fi
