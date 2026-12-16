FROM --platform=linux/amd64 nvidia/cuda:12.4.1-runtime-ubuntu22.04

ENV DEBIAN_FRONTEND=noninteractive \
    PIP_NO_CACHE_DIR=1 \
    PIP_CONSTRAINT=/opt/cinexis-constraints.txt

# System dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 python3-pip git curl ffmpeg ca-certificates patch \
    libgl1 libglib2.0-0 fonts-dejavu-core \
    && rm -rf /var/lib/apt/lists/*

# ComfyUI
WORKDIR /comfyui
RUN git clone https://github.com/comfyanonymous/ComfyUI.git . \
    && git checkout acbf08c

# Preserve core dependency versions across every pip invocation
RUN printf "%s\n" "torch==2.6.0+cu124" "torchvision==0.21.0+cu124" "torchaudio==2.6.0+cu124" "numpy<2" "sageattention==1.0.6" > /opt/cinexis-constraints.txt

# PyTorch CUDA 12.4
RUN pip3 install torch==2.6.0+cu124 torchvision==0.21.0+cu124 torchaudio==2.6.0+cu124 \
    --extra-index-url https://download.pytorch.org/whl/cu124

# NumPy
RUN pip3 install "numpy<2"

# ComfyUI requirements
RUN pip3 install -r requirements.txt

# VideoHelperSuite
RUN git clone https://github.com/Kosinkadink/ComfyUI-VideoHelperSuite.git custom_nodes/ComfyUI-VideoHelperSuite \
    && cd custom_nodes/ComfyUI-VideoHelperSuite && git checkout 3234937ff5f3ca19068aaba5042771514de2429d

# KJNodes
RUN git clone https://github.com/kijai/ComfyUI-KJNodes.git custom_nodes/ComfyUI-KJNodes \
    && cd custom_nodes/ComfyUI-KJNodes && git checkout 7b13271

# WanVideoWrapper
RUN git clone https://github.com/kijai/ComfyUI-WanVideoWrapper.git custom_nodes/ComfyUI-WanVideoWrapper

# Local patches
COPY patches /patches
RUN cd custom_nodes/ComfyUI-WanVideoWrapper && patch -p1 -N --silent < /patches/nodes_sampler.patch || true

# T2V compatibility patches
RUN sed -i 's|if transformer.in_dim == 16:|if False and transformer.in_dim == 16:|' custom_nodes/ComfyUI-WanVideoWrapper/nodes_sampler.py || true

RUN sed -i 's|image_cond = image_embeds.get(|image_cond = None # image_embeds.get(|' custom_nodes/ComfyUI-WanVideoWrapper/nodes_sampler.py || true

RUN sed -i 's|if image_cond is not None:|if False and image_cond is not None:|' custom_nodes/ComfyUI-WanVideoWrapper/nodes_sampler.py || true

RUN sed -i 's|raise ValueError("Empty image embeds must be provided for T2V models")|pass # raise ValueError("Empty image embeds must be provided for T2V models")|' custom_nodes/ComfyUI-WanVideoWrapper/nodes_sampler.py || true

RUN sed -i 's|noise = noise \* latent_timestep / 1000 + (1 - latent_timestep / 1000) \* input_samples|noise = noise * latent_timestep / 1000 + (1 - latent_timestep / 1000) * input_samples if (input_samples is not None and input_samples.shape == noise.shape) else noise|' custom_nodes/ComfyUI-WanVideoWrapper/nodes_sampler.py || true

# Install custom node dependencies
RUN for NODE in /comfyui/custom_nodes/*/requirements.txt; do \
    if [ -f "$NODE" ]; then echo "Installing dependencies for $NODE"; pip3 install -r "$NODE"; fi; \
    done

# Application
WORKDIR /app
COPY requirements.txt .
RUN pip3 install -r requirements.txt && pip3 check

COPY . .

# Entrypoint
RUN chmod +x /app/entrypoint.sh && bash -n /app/entrypoint.sh && python3 -m py_compile /app/handler.py

CMD ["/app/entrypoint.sh"]
