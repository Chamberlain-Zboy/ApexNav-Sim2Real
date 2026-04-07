import cv2
import numpy as np
from vlm.coco_classes import COCO_CLASSES
from vlm.detector.yolov7 import YOLOv7Client
from vlm.segmentor.sam import MobileSAMClient
from vlm.detector.grounding_dino import GroundingDINOClient
from vlm.itm.blip2itm import BLIP2ITMClient
from vlm.utils.get_itm_message import get_itm_message

yolov7_detector = YOLOv7Client(port=12184)
blip2_itm = BLIP2ITMClient(port=12182)
sam_segmentor = MobileSAMClient(port=12183)
dino_detector = GroundingDINOClient(port=12181)


def get_segmentation(segmented_img, idx, detections, img, label, score, color):
    object_mask = np.zeros(img.shape[:2], dtype=np.uint8)
    bbox_denorm = detections.boxes[idx] * np.array(
        [img.shape[1], img.shape[0], img.shape[1], img.shape[0]]
    )
    x1, y1, x2, y2 = [int(v) for v in bbox_denorm]
    bbox_area = (x2 - x1) * (y2 - y1)
    img_area = img.shape[0] * img.shape[1]

    if bbox_area / img_area < 0.99:
        h, w = img.shape[:2]
        box_thickness = max(1, int(round(min(h, w) / 320.0)))
        contour_thickness = max(1, box_thickness + 1)
        label_border_thickness = max(1, box_thickness - 1)
        font_scale = max(0.30, min(0.45, min(h, w) / 900.0))
        text_thickness = 1
        text_padding = 3

        object_mask = sam_segmentor.segment_bbox(img, bbox_denorm.tolist())
        contours, _ = cv2.findContours(
            object_mask, cv2.RETR_TREE, cv2.CHAIN_APPROX_SIMPLE
        )
        for contour in contours:
            cv2.drawContours(segmented_img, [contour], 0, color, contour_thickness)

        cv2.rectangle(
            segmented_img,
            (x1, y1),
            (x2, y2),
            color,
            box_thickness,
        )

        label_text = f"{label} ({score:.2f})"
        (text_width, text_height), _ = cv2.getTextSize(
            label_text, cv2.FONT_HERSHEY_SIMPLEX, font_scale, text_thickness
        )
        label_x = max(0, min(x1, w - text_width - 2 * text_padding))
        label_top = y1 - text_height - 2 * text_padding - 2
        if label_top < 0:
            label_top = min(h - text_height - 2 * text_padding, y1 + 2)
        label_bottom = label_top + text_height + 2 * text_padding

        cv2.rectangle(
            segmented_img,
            (label_x, label_top),
            (label_x + text_width + 2 * text_padding, label_bottom),
            color,
            label_border_thickness,
        )
        cv2.putText(
            segmented_img,
            label_text,
            (label_x + text_padding, label_bottom - text_padding),
            cv2.FONT_HERSHEY_SIMPLEX,
            font_scale,
            (0, 0, 0),
            text_thickness + 1,
            cv2.LINE_AA,
        )
        cv2.putText(
            segmented_img,
            label_text,
            (label_x + text_padding, label_bottom - text_padding),
            cv2.FONT_HERSHEY_SIMPLEX,
            font_scale,
            (255, 255, 255),
            text_thickness,
            cv2.LINE_AA,
        )

    return segmented_img, object_mask

def get_object(right_label, img, cfg, similar_answer):
    score_list = []
    object_masks_list = []
    segmented_img = img.copy()
    label_list = []
    coco_label = []
    dino_label = []
    right_label_list = list(map(str.strip, right_label.split('|')))
    # print(f"right_label_list: {right_label_list}")
    all_answer = right_label_list + similar_answer
    for label in all_answer:
        if label in COCO_CLASSES:
            coco_label.append(label)
        else:
            dino_label.append(label)

    target_needs_open_vocab = any(label not in COCO_CLASSES for label in right_label_list)

    if target_needs_open_vocab:
        dino_label = all_answer
        coco_label = []
        for label in right_label_list:
            if label in COCO_CLASSES:
                coco_label.append(label)
    else:
        # If the target itself is a COCO class, keep the detection path on YOLO only.
        # This avoids blocking the whole callback when open-vocabulary similar labels
        # trigger GroundingDINO but the GroundingDINO extension is unavailable.
        dino_label = [label for label in dino_label if label in right_label_list]

    if coco_label:
        detections = yolov7_detector.predict(img, agnostic_nms=cfg.yolo.agnostic_nms, 
                                            conf_thres=cfg.yolo.confidence_threshold_yolo, iou_thres=cfg.yolo.iou_threshold_yolo)
        for idx in range(len(detections.logits)):
            label_detected = detections.phrases[idx]
            score = detections.logits[idx].item()
            if detections.phrases[idx] in right_label_list:
                segmented_img, object_mask = get_segmentation(
                    segmented_img, idx, detections, img, label_detected, score, color=(255, 0, 0)
                )
                score_list.append(score)
                object_masks_list.append(object_mask)
                label_list.append(0)
            elif detections.phrases[idx] in coco_label:
                segmented_img, object_mask = get_segmentation(
                    segmented_img, idx, detections, img, label_detected, score, color=(0, 255, 0)
                )
                score_list.append(score)
                object_masks_list.append(object_mask)
                label_list.append(list(all_answer).index(label_detected) - len(right_label_list)+1)

    if dino_label:
        caption = ' '.join(f'{item}.  ' for item in dino_label)
        try:
            detections = dino_detector.predict(
                img,
                caption=caption,
                box_threshold=cfg.groundingDINO.confidence_threshold_dino,
                text_threshold=cfg.groundingDINO.text_threshold,
            )
        except Exception as exc:
            print(f"[warn] GroundingDINO unavailable, skipping open-vocabulary detection: {exc}")
            detections = None

        if detections is not None:
            for idx in range(len(detections.logits)):
                label_detected = detections.phrases[idx]
                score = detections.logits[idx].item()
                if label_detected in right_label_list:
                    segmented_img, object_mask = get_segmentation(
                        segmented_img, idx, detections, img, label_detected, score, color=(255, 0, 0)
                    )
                    score_list.append(score)
                    object_masks_list.append(object_mask)
                    label_list.append(0)

                elif label_detected in dino_label:
                    segmented_img, object_mask = get_segmentation(
                        segmented_img, idx, detections, img, label_detected, score, color=(0, 255, 0)
                    )
                    score_list.append(score)
                    object_masks_list.append(object_mask)
                    label_list.append(list(all_answer).index(label_detected) - len(right_label_list)+1)

    return segmented_img, score_list, object_masks_list, label_list

def get_object_with_itm(label, img, cfg):
    score_list = []
    object_masks_list = []
    cosine_list = []
    itm_score_list = []
    segmented_img = img.copy()
    if label in COCO_CLASSES:
        detections = yolov7_detector.predict(img, agnostic_nms=cfg.yolo.agnostic_nms,
                                             conf_thres=cfg.yolo.confidence_threshold_yolo, iou_thres=cfg.yolo.iou_threshold_yolo)
        for idx in range(len(detections.logits)):
            label_detected = detections.phrases[idx]
            score = detections.logits[idx].item()
            if detections.phrases[idx] == label:
                segmented_img, object_mask = get_segmentation(
                    segmented_img, idx, detections, img, label_detected, score, color=(255, 0, 0)
                )
                img_detected = crop_and_expand_box(img, detections, idx)
                # cv2.imshow(f"img_detected{idx}", img_detected)
                cosine, itm_score = get_itm_message(img_detected, label)
                print(f"cosine: {cosine:.3f}, itm_score: {itm_score:.3f}")
                score_list.append(score)
                object_masks_list.append(object_mask)
                cosine_list.append(cosine)
                itm_score_list.append(itm_score)

    else:
        detections = dino_detector.predict(img, caption=label, 
                                           box_threshold=cfg.groundingDINO.confidence_threshold_dino, text_threshold=cfg.groundingDINO.text_threshold)
        for idx in range(len(detections.logits)):
            label_detected = detections.phrases[idx]
            score = detections.logits[idx].item()
            if score > cfg.groundingDINO.confidence_threshold_dino:
                segmented_img, object_mask = get_segmentation(
                    segmented_img, idx, detections, img, label_detected, score, color=(255, 0, 0)
                )
                score_list.append(score)
                object_masks_list.append(object_mask)
                img_detected = crop_and_expand_box(img, detections, idx)
                # cv2.imshow(f"img_detected{idx}", img_detected)
                cosine, itm_score = get_itm_message(img_detected, label)
                print(f"cosine: {cosine}, itm_score: {itm_score}")
                cosine_list.append(cosine)
                itm_score_list.append(itm_score)
    
    return segmented_img, score_list, object_masks_list, cosine_list, itm_score_list


def crop_and_expand_box(img, detections, idx, expand_pixels=0.4):
    # Get bounding box coordinates in [x_min, y_min, x_max, y_max] format
    x_min, y_min, x_max, y_max = detections.boxes[idx]
    x_min = int(x_min * img.shape[1])
    y_min = int(y_min * img.shape[0])
    x_max = int(x_max * img.shape[1])
    y_max = int(y_max * img.shape[0])

    # Expand the box outward; clamp to image boundaries
    x_min = max(int(x_min*(1-expand_pixels)), 0)
    y_min = max(int(y_min*(1-expand_pixels)), 0)
    x_max = min(int(x_max*(1+expand_pixels)), img.shape[1] - 1)
    y_max = min(int(y_max*(1+expand_pixels)), img.shape[0] - 1)

    # Crop the image to keep only the box region
    img_detected = img[y_min:y_max+1, x_min:x_max+1]

    return img_detected
