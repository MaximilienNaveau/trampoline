#!/bin/sh
# What index.html asks, for DSM administrators only:
#   GET   every account's name, one per line
#   POST  the body being a command and an account's name, on two lines:
#         "code" (answers a new code), "revoke", "unrevoke" or "delete"
# The answer is plain text: "ok" on the first line, then what was asked; or,
# when refused, why.
BIN=/var/packages/trampoline/target/bin/trampoline-server
VAR=/var/packages/trampoline/var
AUTH=/usr/syno/synoman/webman/modules/authenticate.cgi

answer() {
    printf 'Content-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\n\r\n'
    printf '%s\n' "$@"
    exit 0
}

# The operator's commands of the server program. Godot writes its own logs
# under $HOME: the package's data folder.
server() {
    HOME="$VAR" "$BIN" --headless --no-header -- "$@" --data "$VAR/server" 2>/dev/null
}

# Read before anything else can. Exactly the length announced: DSM leaves
# the input open after it, and reading on would wait forever. A name is 20
# characters at most, so the whole is under 100 bytes.
body=
if [ "$REQUEST_METHOD" = POST ]; then
    [ "$CONTENT_LENGTH" -le 100 ] 2>/dev/null || answer 'Demande refusée.'
    body=$(head -c "$CONTENT_LENGTH")
fi
# The first line, and the rest.
command=${body%%
*}
name=${body#*
}

# DSM's own check of the session (its cookie and SynoToken are in the
# environment): prints the user's name, or nothing if not logged in.
user=$("$AUTH" </dev/null 2>/dev/null | tr -d '\r\n')
[ -n "$user" ] || answer 'Connecte-toi à DSM, puis rouvre cette page.'
case " $(id -Gn -- "$user" 2>/dev/null) " in
    *' administrators '*) ;;
    *) answer 'Réservé aux administrateurs du NAS.' ;;
esac
# A page of another site can't add this header, so can't use the session.
[ "$HTTP_X_TRAMPOLINE" = 1 ] || answer 'Demande refusée.'

# The files belong to the package's user, which DSM should run this as.
[ -w "$VAR/server" ] || answer \
    "DSM lance cette page sous « $(id -un) », qui ne peut pas modifier les comptes. Voir nas/README.md."

if [ "$REQUEST_METHOD" = POST ]; then
    case $command in
        code)
            code=$(server code "$name" | sed -n 's/^code: //p')
            [ -n "$code" ] || answer 'Aucun code : ce compte existe-t-il ?'
            answer ok "$code"
            ;;
        revoke | unrevoke | delete)
            server "$command" "$name" >/dev/null || answer 'Rien de changé : ce compte existe-t-il ?'
            answer ok
            ;;
    esac
    answer 'Demande refusée.'
fi
names=$(server list) || answer 'Le programme du serveur ne répond pas.'
answer ok "$names"
