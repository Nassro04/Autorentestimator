from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
import joblib
import pandas as pd
import numpy as np
import socket
from zeroconf import ServiceInfo, Zeroconf
from zeroconf.asyncio import AsyncServiceInfo, AsyncZeroconf

app = FastAPI()

# --- mDNS / Zeroconf Setup ---
aiozc = None
service_info = None

def get_local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        # doesn't even have to be reachable
        s.connect(('10.255.255.255', 1)) 
        IP = s.getsockname()[0]
    except Exception:
        IP = '127.0.0.1'
    finally:
        s.close()
    return IP

@app.on_event("startup")
async def startup_event():
    global aiozc, service_info
    local_ip = get_local_ip()
    print(f"📡 Broadcasting service on {local_ip}...")
    
    aiozc = AsyncZeroconf()
    service_info = AsyncServiceInfo(
        "_http._tcp.local.",
        "AutoRentAPI._http._tcp.local.",
        addresses=[socket.inet_aton(local_ip)],
        port=8000,
        properties={},
        server="autorent-api.local.",
    )
    await aiozc.async_register_service(service_info)

@app.on_event("shutdown")
async def shutdown_event():
    global aiozc, service_info
    if aiozc and service_info:
        await aiozc.async_unregister_service(service_info)
        await aiozc.async_close()

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"], # Allow all origins for development
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

# Load Model & Artifacts
try:
    model = joblib.load('model.pkl')
    label_encoders = joblib.load('label_encoders.pkl')
    encoding_maps = joblib.load('encoding_maps.pkl')
    hierarchy = joblib.load('hierarchy.pkl')
    print("✅ Model and basic artifacts loaded successfully.")
except Exception as e:
    print(f"⚠️ Warning: Could not load model. Run train_model.py first. Error: {e}")
    model = None
    label_encoders = {}
    encoding_maps = {}
    hierarchy = {}

# Load Optional Artifacts
try:
    metadata = joblib.load('metadata.pkl')
    confidence_map = joblib.load('confidence_map.pkl')
    print("✅ Optional artifacts loaded.")
except Exception as e:
    print(f"⚠️ Warning: Optional artifacts missing ({e}). Using defaults.")
    metadata = {}
    confidence_map = {}

class CarRequest(BaseModel):
    make: str
    model: str
    year: int
    fuel_type: str = "Gasoline" # Default
    vehicle_type: str = "car"   # Default
    city: str = "New York"      # Default
    state: str = "NY"           # Default
    rating: float = 5.0
    renter_trips_taken: int = 10
    review_count: int = 5

@app.get("/")
def home():
    return {"message": "AutoRent Estimator API is running"}

@app.get("/info")
def get_info():
    """Returns hierarchy of Makes -> Models/Years for UI."""
    if not hierarchy:
        return {"error": "Model not loaded"}
    
    # Structure: { 
    #   "hierarchy": { "Toyota": { "models": ["Camry", ...], "years": [2010, ...] } },
    #   "fuel_types": [...]
    # }

    # Safe extraction helper
    def get_classes(name):
        if name in label_encoders:
            return list(label_encoders[name].classes_)
        return []

    return {
        "hierarchy": hierarchy,
        "fuel_types": get_classes('fuelType'),
        "vehicle_types": get_classes('vehicle.type'),
        "cities": get_classes('location.city'),
        "states": get_classes('location.state')
    }

@app.post("/predict")
def predict_price(request: CarRequest):
    try:
        if not model:
            raise HTTPException(status_code=503, detail="Model is not trained.")

        # 1. Prepare Data
        # Handle Target Encoding (Make/Model)
        make_val = encoding_maps['make_means'].get(request.make)
        if make_val is None:
            # Fallback to global average of make means or similar
            make_val = encoding_maps['make_means'].mean()
        
        model_val = encoding_maps['model_means'].get(request.model)
        if model_val is None:
            model_val = encoding_maps['model_means'].mean()

        # Handle Label Encoding (Fuel, City, etc)
        # Helper to safe encode
        def safe_encode(col, val):
            le = label_encoders.get(col)
            if le:
                try:
                    return le.transform([val])[0]
                except ValueError:
                    # If unknown label, return first class or 0
                    return 0 
            return 0

        fuel_encoded = safe_encode('fuelType', request.fuel_type)
        type_encoded = safe_encode('vehicle.type', request.vehicle_type)
        city_encoded = safe_encode('location.city', request.city)
        state_encoded = safe_encode('location.state', request.state)

        # DataFrame for XGBoost
        # Must match original features columns order used in training:
        # 'vehicle.type', 'vehicle.year', 'fuelType', 'rating', 
        # 'renterTripsTaken', 'reviewCount', 'location.city', 'location.state', 
        # 'model_encoded', 'make_encoded'
        
        input_data = pd.DataFrame([{
            'vehicle.type': type_encoded,
            'vehicle.year': request.year,
            'fuelType': fuel_encoded,
            'rating': request.rating,
            'renterTripsTaken': request.renter_trips_taken,
            'reviewCount': request.review_count,
            'location.city': city_encoded,
            'location.state': state_encoded,
            'model_encoded': model_val,
            'make_encoded': make_val
        }])
        
        # 2. Predict
        log_pred = model.predict(input_data)[0]
        price = np.expm1(log_pred) # Inverse log
        
        # 3. Dynamic Confidence Score
        # Base confidence (from global precision): ~80%
        # Boost/Penalty based on data density (count)
        base_confidence = 60.0
        if metadata and 'model_precision' in metadata:
             # Use slightly lower conservative base
            base_confidence = metadata['model_precision'] - 10 

        # Lookup count
        count = 0
        # Use original strings as keys (train_model.py uses df which has strings)
        key = (request.make, request.model)
        if key in confidence_map:
            count = confidence_map[key]
        
        # Saturation curve: 
        # 0 samples -> base
        # 5 samples -> base + 5%
        # 20 samples -> base + 10%
        # 100+ samples -> 95-99% cap
        
        # Simple sigmoid-like bonus: bonus = MaxBonus * (1 - exp(-k * count))
        max_bonus = 30.0 # Can go up to base + 30
        k = 0.05 # Growth rate
        bonus = max_bonus * (1 - np.exp(-k * count))
        
        confidence = base_confidence + bonus
        confidence = min(99.9, max(1.0, confidence)) # Clamp

        return {
            "estimated_price": round(float(price), 2),
            "confidence_score": round(float(confidence), 1),
            "currency": "USD"
        }
    except Exception as e:
        import traceback
        traceback.print_exc()
        print(f"❌ Error during prediction: {e}")
        raise HTTPException(status_code=500, detail=str(e))

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="0.0.0.0", port=8000)
