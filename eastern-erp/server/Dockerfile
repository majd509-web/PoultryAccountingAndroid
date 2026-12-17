FROM node:22-alpine
ENV NODE_ENV=production
WORKDIR /app
COPY package.json package-lock.json* ./
RUN npm install --omit=dev
COPY src ./src
COPY scripts ./scripts
COPY eastern-erp/database ./database
EXPOSE 8080
CMD ["node","src/server.js"]