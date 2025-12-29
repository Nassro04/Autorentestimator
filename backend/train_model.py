import kagglehub
import pandas as pd
import numpy as np
import os
import joblib
import xgboost as xgb
from sklearn.preprocessing import LabelEncoder
from sklearn.model_selection import train_test_split

# 1. DOWNLOAD & LOAD DATA
print("⏳ Downloading dataset...")
path = kagglehub.dataset_download("kushleshkumar/cornell-car-rental-dataset")
csv_files = [f for f in os.listdir(path) if f.endswith('.csv')]
chemin_complet = os.path.join(path, csv_files[0])

df = pd.read_csv(chemin_complet)
print(f"✅ Loaded: {csv_files[0]}")
print(f"Dimensions: {df.shape}")

# 2. CLEANING & SELECTION
target_col = 'rate.daily'
cols_to_keep = [
    'vehicle.make', 'vehicle.model', 'vehicle.type', 'vehicle.year', 
    'fuelType', 'rating', 'renterTripsTaken', 'reviewCount', 
    'location.city', 'location.state', target_col
]

df_clean = df[cols_to_keep].copy()
df_clean = df_clean.dropna()

# Filter reasonable prices (10$ - 600$)
df_clean = df_clean[(df_clean[target_col] >= 10) & (df_clean[target_col] <= 600)]

# 3. ENCODING
# Target Encoding for Make and Model
model_means = df_clean.groupby('vehicle.model')[target_col].mean()
df_clean['model_encoded'] = df_clean['vehicle.model'].map(model_means)

make_means = df_clean.groupby('vehicle.make')[target_col].mean()
df_clean['make_encoded'] = df_clean['vehicle.make'].map(make_means)

# Save means for inference
encoding_maps = {
    'model_means': model_means,
    'make_means': make_means
}

df_clean = df_clean.drop(columns=['vehicle.model', 'vehicle.make'])

# Label Encoding for other text columns
label_encoders = {}
cols_textes_restantes = ['vehicle.type', 'fuelType', 'location.city', 'location.state']

for col in cols_textes_restantes:
    if col in df_clean.columns:
        le = LabelEncoder()
        df_clean[col] = le.fit_transform(df_clean[col])
        label_encoders[col] = le

# NEW: Create Hierarchy Map for UI
hierarchy = {}
# Group by Make
for make, group in df.groupby('vehicle.make'):
    # Get unique models for this make
    models = sorted(group['vehicle.model'].unique().tolist())
    # Get min/max years or list of years
    years = sorted(group['vehicle.year'].unique().tolist())
    hierarchy[make] = {
        'models': models,
        'years': years
    }

# NEW: State -> City Hierarchy
hierarchy['locations'] = {}
for state, group in df.groupby('location.state'):
    cities = sorted(group['location.city'].unique().tolist())
    hierarchy['locations'][state] = cities

print("✅ Encoding & Hierarchy applied.")

# 4. TRAINING
X = df_clean.drop(columns=[target_col])
y = df_clean[target_col]

# Log transformation
y_log = np.log1p(y)

X_train, X_test, y_train_log, y_test_log = train_test_split(X, y_log, test_size=0.2, random_state=42)

model = xgb.XGBRegressor(
    n_estimators=1000,
    learning_rate=0.05,
    max_depth=7,
    colsample_bytree=0.7,
    subsample=0.7,
    random_state=42,
    n_jobs=-1
)

print("⏳ Training model...")
model.fit(X_train, y_train_log)
print("✅ Model trained!")

# 5. EVALUATION
from sklearn.metrics import r2_score
preds_log = model.predict(X_test)
predictions = np.expm1(preds_log)
y_test_reel = np.expm1(y_test_log)

# Calculate Mean Precision (%)
# Precision = 100 - Mean(Abs(Error) / Real) * 100
errors = abs(y_test_reel - predictions)
percent_errors = (errors / y_test_reel) * 100
mean_precision = 100 - percent_errors.mean()
mean_precision = max(0, mean_precision) # Ensure not negative

print(f"🎯 Model Precision: {mean_precision:.2f}%")

# NEW: Confidence Map (Data Density)
# Count samples per (Make, Model) to estimate reliability
# Group by original columns (not encoded yet, need to access from df before drop?)
# Note: df_clean has encoded values. We can use them directly since input will be encoded too.
# But encoding logic in app is: encode(input).
# So we need a map: {(encoded_make, encoded_model): count}

confidence_map = df.groupby(['vehicle.make', 'vehicle.model']).size().to_dict()
# confidence_map key is tuple (make_val, model_val)

metadata = {
    'model_precision': mean_precision
}

joblib.dump(model, 'model.pkl')
joblib.dump(label_encoders, 'label_encoders.pkl')
joblib.dump(encoding_maps, 'encoding_maps.pkl')
joblib.dump(hierarchy, 'hierarchy.pkl')
joblib.dump(metadata, 'metadata.pkl')
joblib.dump(confidence_map, 'confidence_map.pkl')
print("💾 Artifacts saved: model.pkl, label_encoders.pkl, encoding_maps.pkl, hierarchy.pkl, metadata.pkl, confidence_map.pkl")
