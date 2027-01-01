# Sourced, not run. The development and test variables were named IMSCP_*.
# Give each one that is set its new name, unless that is set too. Existing
# docker/.env files and plugin workflows use the old names.
#
# IMSCP_CONF is not one of them: it names the installed configuration file.
for _name in $(env | sed -n 's/^IMSCP_\([A-Z0-9_]*\)=.*/\1/p'); do # old name
    [ "$_name" = CONF ] && continue
    eval "if [ -z \"\${SERVERPLANE_$_name+set}\" ]; then export SERVERPLANE_$_name=\"\${IMSCP_$_name-}\"; fi" # old name
done
unset _name
