FROM node:24-alpine3.24 AS frontend

WORKDIR /build

# Match the official release workflow so a local Docker build contains the
# production Vite bundle as well as the backend source.
COPY vue3/package.json vue3/package-lock.json ./vue3/
RUN cd vue3 && npm ci --ignore-scripts
COPY vue3 ./vue3
COPY cookbook/locale ./cookbook/locale
RUN cd vue3 && npm run build

FROM python:3.14-alpine3.24

#Install all dependencies.
RUN apk upgrade --no-cache && \
    apk add --no-cache postgresql-libs postgresql-client gettext zlib libjpeg libwebp libxml2-dev libxslt-dev openldap git libgcc libstdc++ nginx tini envsubst nodejs npm

#Print all logs without buffering it.
ENV PYTHONUNBUFFERED=1 \
    DOCKER=true

#This port will be used by gunicorn.
EXPOSE 80 8080

#Create app dir and install requirements.
RUN mkdir /opt/recipes
WORKDIR /opt/recipes

COPY requirements.txt ./

# remove Development dependencies from requirements.txt
RUN sed -i '/# Development/,$d' requirements.txt
RUN apk add --no-cache --virtual .build-deps gcc musl-dev postgresql-dev zlib-dev jpeg-dev libwebp-dev openssl-dev libffi-dev cargo openldap-dev python3-dev xmlsec-dev xmlsec build-base g++ curl rust && \
    python -m venv venv && \
    /opt/recipes/venv/bin/python -m pip install --upgrade pip && \
    venv/bin/pip install wheel==0.48.0 && \
    venv/bin/pip install setuptools_rust==1.13.0 && \
    venv/bin/pip install -r requirements.txt --no-cache-dir &&\
    venv/bin/python -m pip check && \
    apk --purge del .build-deps && \
    venv/bin/python -m pip uninstall -y pip && \
    python -m pip uninstall -y pip

# PyTubeFix resolves Node relative to its Python wheel. Keep that interface
# but use Alpine's Node and npm instead of shipping a second toolchain.
RUN wheel_dir="$(venv/bin/python -c 'from nodejs_wheel.executable import ROOT_DIR; print(ROOT_DIR)')" && \
    test -f "$wheel_dir/bin/node" && \
    rm -rf "$wheel_dir/lib/node_modules" "$wheel_dir/bin" && \
    mkdir "$wheel_dir/bin" && \
    for tool in node npm npx; do \
        test -x "/usr/bin/$tool" && ln -s "/usr/bin/$tool" "$wheel_dir/bin/$tool" || exit 1; \
    done

#Copy project and execute it.
COPY . ./
COPY --from=frontend /build/cookbook/static/vue3 ./cookbook/static/vue3

RUN rm -rf /etc/nginx/http.d && \
    ln -s /opt/recipes/http.d /etc/nginx/http.d && \
    chmod 1777 /opt/recipes/http.d/ && \
    ln -sf /dev/stdout /var/log/nginx/access.log && \
    ln -sf /dev/stderr /var/log/nginx/error.log

# commented for now https://github.com/TandoorRecipes/recipes/issues/3478
#HEALTHCHECK --interval=30s \
#            --timeout=5s \
#            --start-period=10s \
#            --retries=3 \
#            CMD [ "/usr/bin/wget", "--no-verbose", "--tries=1", "--spider", "http://127.0.0.1:8080/openapi" ]

# collect information from git repositories
RUN /opt/recipes/venv/bin/python version.py
# delete git repositories to reduce image size
RUN find . -type d -name ".git" | xargs rm -rf

RUN chmod +x boot.sh
ENTRYPOINT ["/sbin/tini", "--", "/opt/recipes/boot.sh"]
