# Stage 1: builder. Has the compilers needed to install the Python libraries.
FROM python:3.13.3-alpine AS builder

RUN apk add --no-cache gcc musl-dev libpq-dev

WORKDIR /app

# Copy only requirements first, so this slow step is reused when only code changes.
COPY requirements.txt .
RUN pip install --prefix=/install --no-cache-dir -r requirements.txt

COPY . .

# Stage 2: final image. No compilers, so it is smaller and has less to attack.
FROM python:3.13.3-alpine

RUN apk add --no-cache libpq

# The version label. The pipeline passes the commit tag. This is NOT a secret.
ARG GIT_SHA=dev
ENV APP_VERSION=${GIT_SHA}

WORKDIR /app

COPY --from=builder /install /usr/local
COPY --from=builder /app /app

# Run as an ordinary user instead of root.
RUN adduser -D -u 10001 appuser
USER appuser

EXPOSE 5000

CMD ["python", "app.py"]
