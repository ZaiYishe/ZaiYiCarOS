# Hey Zinnia 唤醒词模型使用说明

唤醒词：**"Hey Zinnia"**（仅英文）。模型是 TC-ResNet8，约 4.9M 参数，吃 16kHz 单声道、2 秒音频窗口的 41 维 log-mel 特征，输出唤醒概率（0~1）。

## 在 Zaiyi CarOS 里的集成方式

桌面不直接跑训练脚本，而是拉起一个独立的轻量运行时：

```
models/
├── tc_resnet8_wakeword.onnx(.data)   ← 推理模型（必须同目录）
└── wake/
    ├── wake_runtime.py               ← 麦克风 → log-mel → ONNX → stdout
    └── requirements.txt              ← numpy / onnxruntime / sounddevice
```

- 协议：stdout 一行一条 —— `READY` / `WAKE <prob>` / `ERROR <原因>`；
- 由设置 → 系统 →「语音唤醒」开关启停；检测到唤醒后桌面底部弹出小提示；
- 依赖建议放独立 venv（宿主会自动优先使用 `models/.venv/bin/python3`）：

```bash
python3 -m venv models/.venv
models/.venv/bin/pip install -r models/wake/requirements.txt
# 运行期还需要系统的 PortAudio：sudo apt install libportaudio2
```

- 无麦克风时自测（16k 单声道 wav）：

```bash
models/.venv/bin/python models/wake/wake_runtime.py --selftest 某条音频.wav
```

## 文件清单

| 文件 | 说明 |
|---|---|
| `tc_resnet8_wakeword.onnx` | 推理用 ONNX 模型（测试脚本加载它） |
| `tc_resnet8_wakeword.onnx.data` | ONNX 外置权重，**必须与 .onnx 放在同一目录**，缺一不可 |
| `tc_resnet8_wakeword.pt` | PyTorch 权重（训练/再导出 ONNX 用） |
| `train_history.json` | 训练过程记录（每轮 loss、验证指标） |

GPU 训练指标：测试集准确率 99.0%，漏唤醒率 1.2%，误唤醒率 0.8%。

## 在自己代码里加载

```python
import onnxruntime as ort
sess = ort.InferenceSession("models/tc_resnet8_wakeword.onnx")
# 输入形状: (1, 1, 41, 197) float32，即 2 秒音频的 log-mel 特征
prob = sess.run(None, {sess.get_inputs()[0].name: features})[0][0][1]
```

## 阈值建议

- 默认阈值 **0.5**（对合成语音零漏检、零误报）。
- 真人语音测试若不触发，可降到 **0.35~0.40**；若误触发，可升到 **0.65~0.75**。

## 备份位置

完整模型与训练产物备份在魔搭数据集 `yhxyhxyhx/hey-zinnia-wakeword`，与本目录内容一致：

```bash
modelscope download --dataset yhxyhxyhx/hey-zinnia-wakeword models_out.tar.gz
```
