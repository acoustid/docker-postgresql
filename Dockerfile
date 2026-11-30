ARG PG_VERSION=latest

FROM postgres:$PG_VERSION as builder

ARG WAL_G_VERSION
ARG PG_ACOUSTID_VERSION
ARG PATRONI_VERSION

RUN apt-get update && \
    apt-get install -y \
        python3 \
        python3-venv \
        python3-yaml \
        python3-requests \
        python3-psycopg2 \
        libpq-dev \
        git \
        wget \
        make \
        gcc \
        postgresql-server-dev-$PG_MAJOR

RUN python3 -m venv --system-site-packages /opt/patroni
RUN /opt/patroni/bin/pip install "patroni[kubernetes]==$PATRONI_VERSION"

RUN python3 -m venv --system-site-packages /opt/yacron
RUN /opt/yacron/bin/pip install yacron

RUN git clone -b v${PG_ACOUSTID_VERSION} https://github.com/acoustid/pg_acoustid.git /opt/pg_acoustid && \
    cd /opt/pg_acoustid && \
    make && \
    make install

RUN mkdir -p /opt/wal-g/bin && \
    cd /opt/wal-g/bin && \
    wget https://github.com/wal-g/wal-g/releases/download/v$WAL_G_VERSION/wal-g-pg-24.04-amd64.tar.gz && \
    tar xvf wal-g-pg-24.04-amd64.tar.gz && \
    mv wal-g-pg-24.04-amd64 wal-g && \
    rm *.tar.gz

FROM postgres:$PG_VERSION

RUN apt-get update && \
    apt-get install -y \
        python3 \
        python3-venv \
        python3-yaml \
        python3-requests \
        python3-psycopg2 \
        pgbackrest \
        barman \
        dumb-init \
        curl \
        daemontools \
        lz4 \
        less \
        vim \
        lzop \
        sshpass \
        pv \
        gettext-base \
        postgresql-$PG_MAJOR-wal2json \
        postgresql-$PG_MAJOR-repack

# oom-protect: util-linux's choom carrying CAP_SYS_RESOURCE as a file capability,
# so the entrypoint (running as postgres, not root) can LOWER its own
# oom_score_adj before starting Patroni. Kubernetes gives a Burstable pod an
# adjustment near 1000, which puts postgres level with every stateless pod on the
# node when the kernel picks an OOM victim; one killed backend means a crash
# restart of the whole instance. Lowering needs CAP_SYS_RESOURCE, and a capability
# added in the pod's securityContext reaches a non-root process only through a
# file capability like this one. Group postgres only.
#
# cap_dac_override is needed as well: a process running with file capabilities
# is non-dumpable, which makes its /proc entries root-owned, so without it the
# helper cannot open the oom_score_adj file it is meant to write. Capabilities are
# not passed on to any command it executes.
RUN apt-get install -y --no-install-recommends libcap2-bin && \
    cp /usr/bin/choom /usr/local/bin/oom-protect && \
    chown root:postgres /usr/local/bin/oom-protect && \
    chmod 0750 /usr/local/bin/oom-protect && \
    setcap cap_sys_resource,cap_dac_override+ep /usr/local/bin/oom-protect && \
    apt-get purge -y libcap2-bin

# TimescaleDB, the community build from Timescale's own repository. The PGDG
# package is the Apache-only build, which has no compression or retention
# policies. Installed everywhere, loaded only where a cluster's Patroni config
# puts it in shared_preload_libraries.
ARG TIMESCALEDB_VERSION
# The TimescaleDB version the previous image had (empty when none). When
# bumping TIMESCALEDB_VERSION in versions.sh, set this to the old value.
ARG TIMESCALEDB_PREVIOUS_VERSION
RUN curl -fsSL https://packagecloud.io/timescale/timescaledb/gpgkey -o /etc/apt/keyrings/timescaledb.asc && \
    . /etc/os-release && \
    echo "deb [signed-by=/etc/apt/keyrings/timescaledb.asc] https://packagecloud.io/timescale/timescaledb/debian/ $VERSION_CODENAME main" \
        > /etc/apt/sources.list.d/timescaledb.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends \
        "timescaledb-2-postgresql-$PG_MAJOR=$TIMESCALEDB_VERSION~*" \
        "timescaledb-2-loader-postgresql-$PG_MAJOR=$TIMESCALEDB_VERSION~*" && \
    # The package ships a library for every past release. Keep the current one
    # and the previous image's: a database still on the previous version loads
    # that library until ALTER EXTENSION timescaledb UPDATE moves it on. So
    # every database must be updated before the next version bump drops it.
    find /usr/lib/postgresql/$PG_MAJOR/lib -name 'timescaledb*-[0-9]*.so' \
        ! -name "*-$TIMESCALEDB_VERSION.so" \
        ! -name "*-${TIMESCALEDB_PREVIOUS_VERSION:-none}.so" -delete && \
    for v in $TIMESCALEDB_VERSION $TIMESCALEDB_PREVIOUS_VERSION; do \
        test -f /usr/lib/postgresql/$PG_MAJOR/lib/timescaledb-$v.so && \
        test -f /usr/lib/postgresql/$PG_MAJOR/lib/timescaledb-tsl-$v.so || exit 1; \
    done && \
    rm -rf /var/lib/apt/lists/*

COPY setup_db.sh /docker-entrypoint-initdb.d/setup_db.sh

COPY psql pg_dump pg_dumpall wal-g /usr/local/bin/

COPY scripts/ /postgresql-scripts/

COPY --from=builder /usr/lib/postgresql/$PG_MAJOR/lib/acoustid.so /usr/lib/postgresql/$PG_MAJOR/lib/
COPY --from=builder /usr/share/postgresql/$PG_MAJOR/extension/acoustid* /usr/share/postgresql/$PG_MAJOR/extension/
COPY --from=builder /usr/lib/postgresql/$PG_MAJOR/lib/bitcode/acoustid /usr/lib/postgresql/$PG_MAJOR/lib/bitcode/

COPY --from=builder /opt/wal-g/ /opt/wal-g/

COPY --from=builder /opt/patroni/ /opt/patroni/

RUN ln -s /opt/patroni/bin/patroni /usr/local/bin && \
    ln -s /opt/patroni/bin/patronictl /usr/local/bin

COPY --from=builder /opt/yacron/ /opt/yacron/

RUN ln -s /opt/yacron/bin/yacron /usr/local/bin

RUN curl -L https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64 -o /usr/local/bin/yq && \
    chmod +x /usr/local/bin/yq
