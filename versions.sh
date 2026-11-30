PG_VERSION=18.7
PATRONI_VERSION=4.1.4
WAL_G_VERSION=3.0.8
PG_ACOUSTID_VERSION=1.0.0
TIMESCALEDB_VERSION=2.32.1
# The TimescaleDB version the previous image had, kept so a database still on it
# can load and run ALTER EXTENSION timescaledb UPDATE. Set it to the old
# TIMESCALEDB_VERSION whenever that is bumped; empty when there is none.
TIMESCALEDB_PREVIOUS_VERSION=
