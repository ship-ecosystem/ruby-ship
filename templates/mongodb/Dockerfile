FROM mongo:9.0.8
COPY --chmod=755 docker/ship/mongodb/entrypoint.sh /usr/local/bin/ship-mongo
COPY --chmod=755 docker/ship/mongodb/bootstrap.sh /usr/local/bin/ship-mongo-bootstrap
COPY docker/ship/mongodb/bootstrap.js /usr/local/share/ship-mongo-bootstrap.js
COPY docker/ship/mongodb/health.js /usr/local/share/ship-mongo-health.js
COPY docker/ship/mongodb/app-user.js /docker-entrypoint-initdb.d/10-ship-user.js
ENTRYPOINT ["ship-mongo"]
