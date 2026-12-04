# Docker image for my portfolio website (a static site: HTML + CSS + JS, no backend).
#
# Build:  docker build -t portfolio:1.0 .
# Run:    docker run -d -p 8080:80 portfolio:1.0      → open http://localhost:8080
#
# Start from the official nginx web server on Alpine Linux (small image, ~20 MB).
FROM nginx:alpine

# Copy the website files into nginx's default web folder.
COPY index.html styles.css script.js /usr/share/nginx/html/
# Replace nginx's default site settings with ours (see nginx.conf).
COPY nginx.conf /etc/nginx/conf.d/default.conf

# Documents that the container listens on port 80 (the -p flag above maps it to the laptop).
EXPOSE 80
# No CMD needed: the nginx base image already starts nginx.
