# Stage 1: build the React application into plain static files.
FROM node:22-slim AS build

WORKDIR /app

# Copy only the package files first, so installed libraries are reused when only code changes.
COPY package*.json ./
RUN npm install

COPY . .
RUN npm run build

# Stage 2: serve the finished files with Nginx. No Node in the final image.
FROM nginx:1.27-alpine

COPY --from=build /app/build /usr/share/nginx/html
COPY nginx.conf /etc/nginx/conf.d/default.conf

EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
