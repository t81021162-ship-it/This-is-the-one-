import torch
import torch.nn as nn
from torchvision import models, transforms
from PIL import Image
import os
import sys

device = torch.device("cpu")

classes = ["cats", "dogs", "other"]
model = models.resnet50()
num_ftrs = model.fc.in_features
model.fc = nn.Linear(num_ftrs, len(classes))
model.load_state_dict(torch.load("model.pth", map_location=device))
model = model.to(device)
model.eval()

transform = transforms.Compose([
    transforms.Resize((224, 224)),
    transforms.ToTensor(),
    transforms.Normalize(mean=[0.485, 0.456, 0.406],
                        std=[0.229, 0.224, 0.225])
])

def predict(image_path):
    img = Image.open(image_path).convert("RGB")
    img_tensor = transform(img).unsqueeze(0).to(device)

    with torch.no_grad():
        outputs = model(img_tensor)
        probabilities = torch.softmax(outputs, dim=1)
        predicted_class = torch.argmax(probabilities, dim=1).item()
        confidence = probabilities[0, predicted_class].item()

    return classes[predicted_class], confidence * 100

if __name__ == "__main__":
    if len(sys.argv) > 1:
        image_path = sys.argv[1]
        pred_class, confidence = predict(image_path)
        print(f"Prediction: {pred_class} ({confidence:.1f}% confident)")
    else:
        print("Usage: python predict.py <image_path>")
        print("\nTesting on training images:")
        for class_name in classes:
            class_dir = f"data/{class_name}"
            if os.path.exists(class_dir):
                images = os.listdir(class_dir)[:2]
                for img_file in images:
                    img_path = f"{class_dir}/{img_file}"
                    pred, conf = predict(img_path)
                    print(f"  {img_file}: {pred} ({conf:.1f}%)")
