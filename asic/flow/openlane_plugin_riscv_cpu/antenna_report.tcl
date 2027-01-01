# check_antennas on the routed design; diodes_under_wires.py reads the report
read_db $::env(CURRENT_ODB)
puts "\[INFO\] antenna nets $::env(ANT_WHEN): [check_antennas -report_file $::env(ANT_REPORT)]"
