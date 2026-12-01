# Замер поиска (Р309): ParadeDB pg_search 0.26.8 + RUM из PGDG + pg_trgm — в одном Postgres 18.
FROM paradedb/paradedb:0.26.8-pg18
USER root
RUN apt-get update && apt-get install -y --no-install-recommends postgresql-18-rum && rm -rf /var/lib/apt/lists/*
USER postgres
