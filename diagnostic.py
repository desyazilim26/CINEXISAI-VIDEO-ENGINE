import os
import sys
print("DIAGNOSTIC START", flush=True)
import runpod
def handler(job):
    return {"diagnostic": "ok", "python": sys.version, "volume_present": os.path.isdir("/runpod-volume"), "models_present": os.path.isdir("/runpod-volume/models")}
print("DIAGNOSTIC SDK READY", flush=True)
runpod.serverless.start({"handler": handler})
