# Excalidraw's room server (MIT, https://github.com/excalidraw/excalidraw-room) on a current Node.
# (Its own TypeScript is too old for the libraries it now gets, so a current one builds it.)
# It only passes encrypted drawing updates between the people in a live session; it can't read them.
FROM node:22-alpine
WORKDIR /room
COPY package.json yarn.lock ./
RUN npm install --no-audit --no-fund \
 && npm install --no-save --no-audit --no-fund typescript@5.9
COPY tsconfig.json ./
COPY src ./src
RUN npx tsc && npm prune --omit=dev --no-audit --no-fund
ENV NODE_ENV=production PORT=80
EXPOSE 80
USER node
CMD ["node", "dist/index.js"]
