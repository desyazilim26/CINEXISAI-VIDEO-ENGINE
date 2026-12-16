import os, sys, subprocess, time, tempfile
import runpod
import requests

def handler(job):
    result = {"diagnostic": "comfy-startup", "models": {}}
    root = "/runpod-volume/models"
    for folder, name in [
        ("diffusion_models","wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors"),
        ("diffusion_models","wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors"),
        ("vae","wan_2.1_vae.safetensors"),
        ("text_encoders","umt5_xxl_fp16.safetensors"),
        ("clip_vision","clip_vision_h.safetensors")]:
        path = os.path.join(root,folder,name)
        try:
            from safetensors import safe_open
            with safe_open(path, framework="pt", device="cpu") as f:
                result["models"][name] = {"size":os.path.getsize(path),"keys":len(f.keys())}
        except Exception as e:
            result["models"][name] = str(e)
    with tempfile.TemporaryFile() as log:
        p = subprocess.Popen([sys.executable,"-u","/comfyui/main.py","--listen","127.0.0.1","--port","8188","--disable-auto-launch"],cwd="/comfyui",stdout=log,stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic()+120
            result["ready"] = False
            while time.monotonic()<deadline:
                if p.poll() is not None:
                    result["exit_code"]=p.returncode
                    break
                try:
                    r=requests.get("http://127.0.0.1:8188/system_stats",timeout=2)
                    r.raise_for_status()
                    result["ready"]=True
                    break
                except requests.RequestException:
                    time.sleep(2)
        finally:
            if p.poll() is None:
                p.terminate()
                try: p.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.wait()
            log.seek(0,2)
            log.seek(max(0,log.tell()-16000))
            result["comfy_log"]=log.read().decode("utf-8",errors="replace")
    return result

runpod.serverless.start({"handler":handler})
