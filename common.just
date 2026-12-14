# Shared by the justfile and its modules, each imports it.

# the module's name, or the repository's at the top level, messages are tagged with it
tag := if module_file() == justfile() { file_name(justfile_directory()) } else { file_stem(module_file()) }

# message functions of log.sh, `{{ logger }}` defines them in a recipe
logger := 'tag=' + quote(tag) + "\n" + '. ' + quote(source_directory() / 'log.sh')

# the prefix that runs a command as root, empty when already root
sudo := shell('. "$1"', source_directory() / 'sudo.sh')

[private]
@onpath tool:
    echo 'using {{ require(tool) }}' > /dev/null
