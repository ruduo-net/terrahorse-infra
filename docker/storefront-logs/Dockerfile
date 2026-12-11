FROM public.ecr.aws/aws-cli/aws-cli:2.42.4 AS aws-cli
FROM python:3.14-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    AWS_CONFIG_FILE=/opt/storefront-logs/aws-config \
    AWS_EC2_METADATA_DISABLED=true

WORKDIR /opt/storefront-logs
COPY --from=aws-cli /usr/local/aws-cli /usr/local/aws-cli
RUN ln -s /usr/local/aws-cli/v2/current/bin/aws /usr/local/bin/aws \
    && python -m pip install --no-cache-dir 'duckdb==1.5.6'

COPY docker/storefront-logs/aws-config docker/storefront-logs/install-session.py ./
COPY scripts/analyze-storefront-logs.py scripts/storefront_log_dashboard.py scripts/storefront_log_journeys.py ./
COPY scripts/storefront-log-ui/ ./storefront-log-ui/
ENTRYPOINT ["python", "analyze-storefront-logs.py"]
