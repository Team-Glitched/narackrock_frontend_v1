FROM node:22-alpine AS source

WORKDIR /app
COPY package.json package-lock.json .npmrc ./
COPY scripts/install-ci.mjs ./scripts/install-ci.mjs
RUN --mount=type=cache,id=narackrock-frontend-npm,target=/root/.npm,sharing=locked \
    npm run install:ci

COPY . .

FROM source AS checks
RUN --mount=type=cache,id=narackrock-frontend-eslint,target=/var/cache/eslint,sharing=locked \
    npm run lint -- --cache --cache-strategy content --cache-location /var/cache/eslint/.eslintcache \
    && npm test \
    && touch /checks-passed

FROM source AS build
ARG VITE_API_BASE_URL=https://api.narackrock.com
ARG VITE_GOOGLE_CLIENT_ID
ENV VITE_API_BASE_URL=${VITE_API_BASE_URL} \
    VITE_GOOGLE_CLIENT_ID=${VITE_GOOGLE_CLIENT_ID}
RUN --mount=type=cache,id=narackrock-frontend-tsc,target=/var/cache/typescript,sharing=locked \
    test -n "$VITE_API_BASE_URL" && test -n "$VITE_GOOGLE_CLIENT_ID" \
    && npm run typecheck -- --incremental --tsBuildInfoFile /var/cache/typescript/web.tsbuildinfo \
    && npm run build:web

# BuildKit can run checks and bundling in parallel, but the image requires both.
RUN --mount=type=bind,from=checks,source=/checks-passed,target=/checks-passed \
    test -f /checks-passed

FROM nginx:1.28-alpine AS runtime

RUN addgroup -g 10001 app && adduser -D -H -u 10001 -G app app
COPY nginx.conf /etc/nginx/nginx.conf
COPY --from=build /app/dist/ /usr/share/nginx/html/
USER 10001:10001
EXPOSE 8080
ENTRYPOINT ["nginx"]
CMD ["-g", "daemon off;"]
