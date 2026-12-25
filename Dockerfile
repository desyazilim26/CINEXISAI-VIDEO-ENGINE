FROM ghcr.io/desyazilim26/cinexisai-video-engine@sha256:84aea4edb4fff0aea61c4daffcf268a9dad0a33c1c217976ecd7f5e71378c5fe
WORKDIR /app
COPY entrypoint.sh handler.py /app/
COPY workflows/wan22_i2v_api.json /app/workflows/wan22_i2v_api.json
COPY workflows/wan22_t2v_api.json /app/workflows/wan22_t2v_api.json
RUN command -v flock && chmod +x /app/entrypoint.sh && bash -n /app/entrypoint.sh && python3 -m py_compile /app/handler.py && python3 -c "import requests, runpod, safetensors"
CMD ["/app/entrypoint.sh"]
