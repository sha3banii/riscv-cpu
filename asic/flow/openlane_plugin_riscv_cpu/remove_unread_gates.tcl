# Right before detailed routing: timing repair leaves some copied gates that drive nothing.
source $::env(SCRIPTS_DIR)/openroad/common/io.tcl
read_current_odb
source $::env(UNREAD_GATES_SCRIPT)
remove_unread_gates
write_views
